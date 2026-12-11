require 'rails_helper'

module Tang
  describe NotifyExpiringCards do
    include ActiveJob::TestHelper

    let(:stripe_helper) { StripeMock.create_test_helper }
    let(:now) { Time.utc(2027, 1, 20, 12) }
    let(:next_charge_at) { Time.utc(2027, 2, 2, 12) }

    before do
      StripeMock.start
      Tang.delayed_email = true
    end

    after do
      Tang.delayed_email = false
      Tang.card_expiring_lead_time = 14.days
      Tang.customer_card_expiring_enabled = true
      StripeMock.stop
    end

    let!(:subscription) { create_stripe_backed_subscription(stripe_helper) }
    let(:customer) { subscription.customer }
    let!(:card) do
      FactoryBot.create(:card, customer: customer, brand: 'Visa', last4: '4242', exp_month: 1, exp_year: 2027)
    end

    # The saved card as Stripe has it, unless given another id.
    def stripe_card(exp_month, exp_year, last4: '4242', brand: 'Visa', id: card.stripe_id)
      { id: id, object: 'card', exp_month: exp_month, exp_year: exp_year, last4: last4, brand: brand }
    end

    def checked(exp_month, exp_year, saved: true, last4: '4242', brand: 'Visa', stripe_id: card.stripe_id)
      { 'stripe_id' => stripe_id, 'brand' => brand, 'last4' => last4, 'exp_month' => exp_month,
        'exp_year' => exp_year, 'saved' => saved }
    end

    def stripe_payment_method(exp_month, exp_year, type: 'card')
      card = type == 'card' ? { exp_month: exp_month, exp_year: exp_year, last4: '4444', brand: 'mastercard' } : nil
      { id: "pm_#{exp_month}_#{exp_year}", object: 'payment_method', type: type, card: card }
    end

    # The subscription as Stripe has it now: active, renewing at
    # next_charge_at, charging a card that expires 01/2027, unless overridden.
    def stripe_subscription(overrides = {})
      { status: 'active', cancel_at_period_end: false, cancel_at: nil, pause_collection: nil,
        current_period_end: next_charge_at.to_i, default_payment_method: nil, default_source: nil,
        customer: { id: 'cus_1', object: 'customer', invoice_settings: { default_payment_method: nil },
                    default_source: stripe_card(1, 2027) } }.deep_merge(overrides)
    end

    # Records the requests sent to Stripe and answers every subscription read
    # with the given fields. The mock does not model expand.
    def stripe_answers(overrides = {}, &also)
      record_stripe_requests do |method, path, _params, data|
        next data unless method == :get && path.start_with?('/v1/subscriptions/')

        also&.call(path)
        data.merge(stripe_subscription(overrides))
      end
    end

    def run(at: now, dry_run: false)
      NotifyExpiringCards.call(now: at, dry_run: dry_run)
    end

    def expiring_mail
      have_enqueued_mail(StripeMailer, :customer_card_expiring)
    end

    def recorded(card)
      card.reload.slice(:expiring_email_exp_month, :expiring_email_exp_year, :expiring_email_sent_at).values
    end

    it 'emails an active subscription once and records the month, year and time' do
      stripe_answers

      expect { run }.to have_enqueued_mail(StripeMailer, :customer_card_expiring)
        .with(subscription, Time.zone.at(next_charge_at.to_i), checked(1, 2027)).once
      expect(recorded(card)).to eq([1, 2027, now])
    end

    it 'sends nothing later when the saved card is replaced before the email is delivered' do
      stripe_answers
      clear_enqueued_jobs
      expect { run }.to expiring_mail.once
      card.update_columns(stripe_id: 'card_replacement', exp_month: 1, exp_year: 2030, last4: '1881')

      expect { perform_enqueued_jobs }.not_to(change { ActionMailer::Base.deliveries.count })
    end

    it 'emails a trialing subscription whose trial ends inside the lead time' do
      subscription.update_columns(status: 'trialing')
      stripe_answers(status: 'trialing', current_period_end: Time.utc(2027, 2, 1, 12).to_i)

      expect { run }.to expiring_mail.once
      expect(recorded(card)).to eq([1, 2027, now])
    end

    it 'delivers now when delayed_email is off' do
      Tang.delayed_email = false
      stripe_answers

      expect { run }.to change { ActionMailer::Base.deliveries.count }.by(1)
      expect(ActionMailer::Base.deliveries.last.to).to eq([customer.email])
    end

    it 'sends nothing and changes nothing on a second run, without reading Stripe' do
      stripe_answers
      run
      requests = stripe_answers
      before = card.reload.attributes

      expect { run }.not_to expiring_mail
      expect(card.reload.attributes).to eq(before)
      expect(requests).to be_empty
    end

    it 'sends one email when another run records the expiry first' do
      stripe_answers do
        Card.where(id: card.id).update_all(expiring_email_exp_month: 1, expiring_email_exp_year: 2027,
                                           expiring_email_sent_at: now - 1.minute)
      end

      report = nil
      expect { report = run }.not_to expiring_mail
      expect(report.emailed).to eq(0)
      expect(recorded(card)).to eq([1, 2027, now - 1.minute])
    end

    it 'takes a later expiry from Stripe, sends nothing, and stops reading Stripe for the card' do
      stripe_answers(customer: { default_source: stripe_card(1, 2030, last4: '1881', brand: 'Discover') })

      report = nil
      expect { report = run }.not_to expiring_mail
      expect(report.card_fine).to eq(1)
      card.reload
      expect([card.exp_month, card.exp_year, card.last4, card.brand]).to eq([1, 2030, '1881', 'Discover'])
      expect(recorded(card)).to eq([nil, nil, nil])

      requests = stripe_answers
      run
      expect(requests).to be_empty
    end

    it 'leaves a card replaced while Stripe is read as its replacement wrote it' do
      # The replacement is saved during the Stripe read, after the run loaded
      # the card, and Stripe returns the old card, renewed.
      replaced = nil
      stripe_answers(customer: { default_source: stripe_card(1, 2030, last4: '1881', brand: 'Discover') }) do
        card.update_columns(stripe_id: 'card_replacement', exp_month: 9, exp_year: 2033, last4: '0005',
                            brand: 'Amex')
        replaced = card.reload.attributes
      end

      expect { run }.not_to expiring_mail
      card.reload
      expect([card.stripe_id, card.exp_month, card.exp_year, card.last4, card.brand])
        .to eq(['card_replacement', 9, 2033, '0005', 'Amex'])
      expect(card.attributes).to eq(replaced)
    end

    describe 'a charged card that is not the saved card' do
      let(:identity) { %i[stripe_id exp_month exp_year last4 brand fingerprint] }

      it 'decides from the charged card, records its expiry, and leaves the saved card as it was' do
        stripe_answers(default_payment_method: stripe_payment_method(12, 2026))
        before = card.reload.slice(*identity)

        expect { run }.to have_enqueued_mail(StripeMailer, :customer_card_expiring)
          .with(subscription, Time.zone.at(next_charge_at.to_i),
                checked(12, 2026, saved: false, last4: '4444', brand: 'mastercard', stripe_id: 'pm_12_2026')).once
        expect(card.reload.slice(*identity)).to eq(before)
        expect(recorded(card)).to eq([12, 2026, now])

        expect { run }.not_to expiring_mail
      end

      it 'sends nothing when it is fine, and leaves the saved card as it was' do
        stripe_answers(default_source: stripe_card(1, 2030, id: 'card_other', last4: '1881', brand: 'Discover'))
        before = card.reload.slice(*identity)

        report = nil
        expect { report = run }.not_to expiring_mail
        expect(report.card_fine).to eq(1)
        expect(card.reload.slice(*identity)).to eq(before)
        expect(recorded(card)).to eq([nil, nil, nil])
      end
    end

    context 'with a yearly plan' do
      before do
        subscription.plan.update_columns(interval: 'year')
        card.update_columns(exp_month: 3, exp_year: 2027)
      end

      it 'waits until the renewal is inside the lead time' do
        stripe_answers(current_period_end: Time.utc(2027, 11, 15).to_i,
                       customer: { default_source: stripe_card(3, 2027) })

        expect { run(at: Time.utc(2027, 3, 25)) }.not_to expiring_mail
        expect(recorded(card)).to eq([nil, nil, nil])

        expect { run(at: Time.utc(2027, 11, 5)) }.to expiring_mail.once
        expect(recorded(card)).to eq([3, 2027, Time.utc(2027, 11, 5)])
      end
    end

    it 'sends nothing for a card that expires inside the lead time but after the next charge' do
      stripe_answers(current_period_end: Time.utc(2027, 1, 25).to_i)

      expect { run }.not_to expiring_mail
      expect(recorded(card)).to eq([nil, nil, nil])
    end

    it 'emails about a card whose last month is already past' do
      card.update_columns(exp_month: 11, exp_year: 2026)
      stripe_answers(customer: { default_source: stripe_card(11, 2026) })

      expect { run }.to expiring_mail.once
      expect(recorded(card)).to eq([11, 2026, now])
    end

    it 'treats a card as good through the last day of its expiry month, UTC' do
      stripe_answers(current_period_end: Time.utc(2027, 1, 31, 23, 59, 59).to_i)
      expect { run }.not_to expiring_mail

      stripe_answers(current_period_end: Time.utc(2027, 2, 1).to_i)
      expect { run }.to expiring_mail.once
    end

    describe 'what Stripe says about the subscription' do
      {
        'past_due' => { status: 'past_due' },
        'canceled' => { status: 'canceled' },
        'set to cancel at period end' => { cancel_at_period_end: true, cancel_at: Time.utc(2027, 2, 2, 12).to_i },
        'set to cancel at a date' => { cancel_at: Time.utc(2027, 3, 1).to_i },
        'paused' => { pause_collection: { behavior: 'void', resumes_at: nil } }
      }.each do |state, fields|
        it "sends nothing when Stripe shows it #{state} and the local record says active" do
          stripe_answers(fields)

          expect { run }.not_to expiring_mail
          expect(subscription.reload.status).to eq('active')
          expect(recorded(card)).to eq([nil, nil, nil])
        end
      end
    end

    describe 'what is never sent to Stripe' do
      {
        'the local subscription is canceled' => -> { subscription.update_columns(status: 'canceled') },
        'it has a pending cancel' => -> { subscription.update_columns(cancel_at: Time.utc(2027, 2, 2)) },
        'it is paused' => -> { subscription.update_columns(pause_behavior: 'void') },
        "the customer's flag is false" => -> { customer.update_columns(customer_card_expiring_emails_enabled: false) },
        'the customer has no email address' => -> { customer.update_columns(email: '') },
        'the customer has no card' => -> { card.delete },
        'the switch is off' => -> { Tang.customer_card_expiring_enabled = false }
      }.each do |condition, setup|
        it "sends nothing and reads nothing when #{condition}" do
          instance_exec(&setup)
          requests = stripe_answers

          expect { run }.not_to expiring_mail
          expect(requests).to be_empty
          expect(recorded(card)).to eq([nil, nil, nil]) if Card.exists?(card.id)
        end
      end
    end

    describe 'the card Stripe will charge' do
      fine = { default_payment_method: nil, default_source: nil }

      {
        "the subscription's default_payment_method" => {
          default_payment_method: :expiring_payment_method, default_source: :fine_card,
          customer: { invoice_settings: { default_payment_method: :fine_payment_method }, default_source: :fine_card }
        },
        "the subscription's default_source" => {
          default_source: :expiring_card,
          customer: { invoice_settings: { default_payment_method: :fine_payment_method }, default_source: :fine_card }
        },
        "the customer's default payment method" => {
          customer: { invoice_settings: { default_payment_method: :expiring_payment_method },
                      default_source: :fine_card }
        },
        "the customer's default_source" => {
          customer: { invoice_settings: { default_payment_method: nil }, default_source: :expiring_card }
        }
      }.each do |position, layout|
        it "is #{position} when nothing before it is set" do
          objects = { expiring_payment_method: stripe_payment_method(12, 2026),
                      expiring_card: stripe_card(12, 2026),
                      fine_payment_method: stripe_payment_method(1, 2030),
                      fine_card: stripe_card(1, 2030) }
          resolve = ->(value) { value.is_a?(Hash) ? value.transform_values(&resolve) : objects.fetch(value, value) }
          stripe_answers(fine.deep_merge(resolve.call(layout)))

          expect { run }.to expiring_mail.once
          expect(recorded(card).first(2)).to eq([12, 2026])
        end
      end

      it 'sends nothing when the default payment method is not a card' do
        stripe_answers(default_payment_method: stripe_payment_method(nil, nil, type: 'us_bank_account'))

        expect { run }.not_to expiring_mail
        expect(recorded(card)).to eq([nil, nil, nil])
      end
    end

    it 'moves the line with the lead time' do
      stripe_answers(current_period_end: Time.utc(2027, 2, 10).to_i)
      expect { run }.not_to expiring_mail

      Tang.card_expiring_lead_time = 30.days
      expect { run }.to expiring_mail.once
    end

    it 'defaults the lead time to 14 days' do
      expect(Tang.card_expiring_lead_time).to eq(14.days)
    end

    it 'makes only GET requests to Stripe, at most two per customer considered' do
      other = create_stripe_backed_subscription(stripe_helper)
      FactoryBot.create(:card, customer: other.customer, exp_month: 1, exp_year: 2027)
      requests = stripe_answers

      report = run

      expect(report.considered).to eq(2)
      expect(requests.map(&:first).uniq).to eq([:get])
      expect(requests.length).to be <= 2 * report.considered
    end

    it 'reports in a dry run the customers a real run emails, and sends and writes nothing' do
      fine = create_stripe_backed_subscription(stripe_helper)
      fine_card = FactoryBot.create(:card, customer: fine.customer, exp_month: 1, exp_year: 2027)
      paused = create_stripe_backed_subscription(stripe_helper)
      FactoryBot.create(:card, customer: paused.customer, exp_month: 1, exp_year: 2027)
      answers = { fine.stripe_id => { customer: { default_source: stripe_card(1, 2030, id: fine_card.stripe_id) } },
                  paused.stripe_id => { pause_collection: { behavior: 'void' } } }
      record_stripe_requests do |method, path, _params, data|
        next data unless method == :get && path.start_with?('/v1/subscriptions/')

        data.merge(stripe_subscription(answers.fetch(path.split('/').last.split('?').first, {})))
      end
      before = Card.order(:id).map(&:attributes)

      dry = nil
      expect { dry = run(dry_run: true) }.not_to expiring_mail
      expect(Card.order(:id).map(&:attributes)).to eq(before)
      expect(dry.emailed_ids).to eq([customer.id])
      expect(dry.to_s).to include('Dry run')

      real = run
      expect(real.emailed_ids).to eq(dry.emailed_ids)
      expect(fine_card.reload.exp_year).to eq(2030)
    end

    describe 'the record names the card' do
      def recorded_id(card)
        card.reload.expiring_email_card_stripe_id
      end

      # The saved card is replaced by another with the same expiry, as saving
      # a new card does, and Stripe now charges the new one.
      def replace_card
        card.update_columns(stripe_id: 'card_replacement', last4: '1881')
        stripe_answers(customer: { default_source: stripe_card(1, 2027, id: 'card_replacement', last4: '1881') })
      end

      it "records the charged card's Stripe id with its month, year and time, once" do
        stripe_answers

        expect { run }.to expiring_mail.once
        expect(recorded(card)).to eq([1, 2027, now])
        expect(recorded_id(card)).to eq(card.stripe_id)
        expect { run }.not_to expiring_mail
      end

      it 'sends one email when another run records the same card first' do
        stripe_answers do
          Card.where(id: card.id).update_all(expiring_email_exp_month: 1, expiring_email_exp_year: 2027,
                                             expiring_email_card_stripe_id: card.stripe_id)
        end

        expect { run }.not_to expiring_mail
      end

      it 'emails once about a replacement card with the same expiry' do
        stripe_answers
        expect { run }.to expiring_mail.once
        replace_card

        expect { run }.to have_enqueued_mail(StripeMailer, :customer_card_expiring)
          .with(subscription, Time.zone.at(next_charge_at.to_i),
                checked(1, 2027, last4: '1881', stripe_id: 'card_replacement')).once
        expect(recorded_id(card)).to eq('card_replacement')
        expect { run }.not_to expiring_mail
      end

      it 'emails about the replacement when the card was replaced before the email was delivered' do
        stripe_answers
        clear_enqueued_jobs
        expect { run }.to expiring_mail.once
        replace_card
        expect { perform_enqueued_jobs }.not_to(change { ActionMailer::Base.deliveries.count })

        expect { run }.to expiring_mail.once
        expect { run }.not_to expiring_mail
      end

      it 'still counts a record with no card id, for the saved card' do
        card.update_columns(expiring_email_exp_month: 1, expiring_email_exp_year: 2027, expiring_email_sent_at: now)
        requests = stripe_answers

        expect { run }.not_to expiring_mail
        expect(requests).to be_empty
      end

      it 'still counts a record with no card id, for a charged card that is not the saved card' do
        card.update_columns(expiring_email_exp_month: 12, expiring_email_exp_year: 2026, expiring_email_sent_at: now)
        stripe_answers(default_payment_method: stripe_payment_method(12, 2026))

        expect { run }.not_to expiring_mail
      end

      it 'records a charged card that is not the saved card; a further run reads Stripe and sends nothing' do
        stripe_answers(default_payment_method: stripe_payment_method(12, 2026))
        expect { run }.to expiring_mail.once
        expect(recorded_id(card)).to eq('pm_12_2026')

        requests = stripe_answers(default_payment_method: stripe_payment_method(12, 2026))
        expect { run }.not_to expiring_mail
        expect(requests).not_to be_empty
      end

      context 'when the host has not added the column' do
        around do |example|
          ignored = Card.ignored_columns
          Card.ignored_columns = ignored + %w[expiring_email_card_stripe_id]
          Card.reset_column_information
          example.run
        ensure
          Card.ignored_columns = ignored
          Card.reset_column_information
        end

        it 'records the month and year, emails once, and reports the same customers in a dry run' do
          stripe_answers

          expect(run(dry_run: true).emailed_ids).to eq([customer.id])
          expect { run }.to expiring_mail.once
          expect(recorded(card)).to eq([1, 2027, now])
          expect { run }.not_to expiring_mail
        end
      end
    end

    it 'reports a Stripe error with the customer id and carries on' do
      broken = FactoryBot.create(:subscription)
      FactoryBot.create(:card, customer: broken.customer, exp_month: 1, exp_year: 2027)
      stripe_answers

      report = nil
      expect { report = run }.to expiring_mail.once
      expect(report.failures.keys).to eq([broken.customer_id])
      expect(report.emailed_ids).to eq([customer.id])
      expect(report).to be_failed
      expect(report.to_s).to include(broken.customer_id.to_s)
    end

    it 'reports no email address, name, card number or expiry' do
      customer.update_columns(email: 'private.person@example.com')
      card.update_columns(name: 'Private Person', last4: '9731', exp_month: 1, exp_year: 2027)
      broken = FactoryBot.create(:subscription)
      FactoryBot.create(:card, customer: broken.customer, name: 'Other Person', last4: '5309',
                               exp_month: 12, exp_year: 2026)
      stripe_answers(customer: { default_source: stripe_card(1, 2027, last4: '9731') })

      text = run.to_s

      expect(text).to include(customer.id.to_s, broken.customer_id.to_s)
      [customer.email, broken.customer.email, 'Private', 'Other', '9731', '5309', '2027', '2026'].each do |detail|
        expect(text).not_to include(detail)
      end
    end
  end
end
