require 'rails_helper'

# Stripe can change a saved card without the host, for example when its card
# updater renews one. These events bring the saved card up to date from
# Stripe as it is now.
describe 'Card events', type: :request do
  include ActiveJob::TestHelper

  before { StripeMock.start }
  after { StripeMock.stop }

  let(:stripe_helper) { StripeMock.create_test_helper }
  let(:stripe_customer) do
    Stripe::Customer.create(source: stripe_helper.generate_card_token(last4: '4242', exp_month: 1, exp_year: 2027))
  end
  let(:customer) { FactoryBot.create(:customer, stripe_id: stripe_customer.id) }
  let!(:card) do
    FactoryBot.create(:card, customer: customer, stripe_id: stripe_customer.default_source,
                             brand: 'Visa', last4: '4242', exp_month: 1, exp_year: 2027)
  end
  let(:renewed) { { exp_month: 1, exp_year: 2030, last4: '1881', brand: 'Discover' } }

  # Posts the event. Every read other than the event's answers with the
  # fields in now, standing in for the object as Stripe has it now.
  def deliver(event, now: {})
    allow(Stripe::Webhook).to receive(:construct_event).and_return(event)
    requests = record_stripe_requests do |method, path, _params, data|
      method == :get && !path.start_with?('/v1/events/') ? data.deep_merge(now) : data
    end
    post '/stripe_event', params: { id: event.id }
    expect(response.code).to eq('200')
    requests
  end

  def source_updated(fields = {})
    StripeMock.mock_webhook_event('customer.source.updated', id: card.stripe_id, customer: stripe_customer.id,
                                                             exp_month: 2, exp_year: 2028, last4: '4242', **fields)
  end

  # stripe-ruby-mock has no fixture for this event.
  def automatically_updated(payment_method)
    Stripe::Event.construct_from(StripeMock.instance.generate_webhook_event(
                                   object: 'event', type: 'payment_method.automatically_updated',
                                   created: Time.now.to_i, data: { object: payment_method }
                                 ))
  end

  def card_payment_method
    Stripe::PaymentMethod.create(type: 'card', card: { number: '4242424242424242', exp_month: 1, exp_year: 2027 })
  end

  def details(card)
    card.reload.slice(:stripe_id, :exp_month, :exp_year, :last4, :brand).values
  end

  def event_read(event)
    [:get, "/v1/events/#{event.id}", {}]
  end

  describe 'customer.source.updated' do
    it "writes the card as Stripe has it now, not the event's values, with one GET" do
      event = source_updated

      requests = deliver(event, now: renewed)

      expect(details(card)).to eq([card.stripe_id, 1, 2030, '1881', 'Discover'])
      expect(requests).to eq([event_read(event),
                              [:get, "/v1/customers/#{stripe_customer.id}/sources/#{card.stripe_id}", {}]])
    end

    it 'leaves a run nothing to ask Stripe about once the card is renewed' do
      FactoryBot.create(:subscription, customer: customer)
      deliver(source_updated, now: renewed)
      requests = record_stripe_requests

      report = Tang::NotifyExpiringCards.call(now: Time.utc(2027, 1, 20))

      expect(report.considered).to eq(0)
      expect(requests).to be_empty
    end

    {
      'a card no row holds' => { id: 'card_unknown' },
      'a bank account' => { object: 'bank_account' },
      'a customer the host does not know' => { id: 'card_elsewhere', customer: 'cus_unknown' }
    }.each do |object, fields|
      it "changes nothing and reads nothing for #{object}" do
        event = source_updated(fields)
        before = card.reload.attributes

        requests = deliver(event, now: renewed)

        expect(card.reload.attributes).to eq(before)
        expect(requests).to eq([event_read(event)])
      end
    end

    it 'changes nothing for a source Stripe no longer has' do
      Stripe::Customer.delete_source(stripe_customer.id, card.stripe_id)
      before = card.reload.attributes

      deliver(source_updated)

      expect(card.reload.attributes).to eq(before)
    end

    it 'handles an event id delivered twice once' do
      event = source_updated
      deliver(event, now: renewed)

      requests = deliver(event, now: { exp_year: 2031 })

      expect(card.reload.exp_year).to eq(2030)
      expect(requests).to be_empty
    end
  end

  describe 'payment_method.automatically_updated' do
    let(:payment_method) { card_payment_method }
    let(:stripe_now) { { card: { exp_month: 4, exp_year: 2031, last4: '5555', brand: 'mastercard' } } }

    before { card.update_columns(stripe_id: payment_method.id) }

    it "writes the card as Stripe has it now, not the event's values, with one GET" do
      event = automatically_updated(payment_method.to_hash.deep_merge(card: { exp_month: 2, exp_year: 2028 }))

      requests = deliver(event, now: stripe_now)

      expect(details(card)).to eq([payment_method.id, 4, 2031, '5555', 'mastercard'])
      expect(requests).to eq([event_read(event), [:get, "/v1/payment_methods/#{payment_method.id}", {}]])
    end

    {
      'an id no row holds' => { id: 'pm_unknown' },
      'a payment method that is not a card' => { type: 'sepa_debit' }
    }.each do |object, fields|
      it "changes nothing and reads nothing for #{object}" do
        event = automatically_updated(payment_method.to_hash.merge(fields))
        before = card.reload.attributes

        requests = deliver(event, now: stripe_now)

        expect(card.reload.attributes).to eq(before)
        expect(requests).to eq([event_read(event)])
      end
    end
  end

  it 'sends no email, writes nothing to Stripe, keeps one row, and leaves the record as it was' do
    record = { expiring_email_exp_month: 1, expiring_email_exp_year: 2027,
               expiring_email_sent_at: Time.utc(2027, 1, 10), expiring_email_card_stripe_id: card.stripe_id }
    card.update_columns(record)
    payment_method = card_payment_method
    other = FactoryBot.create(:card, stripe_id: payment_method.id, expiring_email_exp_month: 1,
                                     expiring_email_exp_year: 2027)
    requests = []

    expect do
      requests += deliver(source_updated, now: renewed)
      requests += deliver(automatically_updated(payment_method.to_hash), now: { card: { exp_year: 2031 } })
    end.not_to(change { [Tang::Card.count, ActionMailer::Base.deliveries.count] })

    expect(enqueued_jobs).to be_empty
    expect(requests.map(&:first).uniq).to eq([:get])
    expect(card.reload.slice(*record.keys).symbolize_keys).to eq(record)
    expect(other.reload.slice(:exp_year, :expiring_email_exp_month, :expiring_email_exp_year).values)
      .to eq([2031, 1, 2027])
  end

  describe 'customer.updated' do
    let(:run_at) { Time.utc(2027, 1, 20) }

    # A card added to the customer in Stripe, made their default unless asked
    # not to.
    def stripe_card(exp_month:, exp_year:, last4: '1881', brand: 'Discover', default: true)
      token = stripe_helper.generate_card_token(last4: last4, exp_month: exp_month, exp_year: exp_year, brand: brand)
      added = Stripe::Customer.create_source(stripe_customer.id, source: token)
      Stripe::Customer.update(stripe_customer.id, default_source: added.id) if default
      added
    end

    # stripe-ruby-mock's fixture for this event names no change of default.
    def default_changed(to, customer_id: stripe_customer.id, previous: { default_source: card.stripe_id })
      Stripe::Event.construct_from(StripeMock.instance.generate_webhook_event(
                                     object: 'event', type: 'customer.updated', created: Time.now.to_i,
                                     data: { object: { id: customer_id, object: 'customer', default_source: to },
                                             previous_attributes: previous }
                                   ))
    end

    def customer_read
      [:get, "/v1/customers/#{stripe_customer.id}", { expand: ['default_source'] }]
    end

    def records
      Tang::Card.order(:id).pluck(:id, :expiring_email_exp_month, :expiring_email_exp_year,
                                  :expiring_email_sent_at, :expiring_email_card_stripe_id)
    end

    # Delivers the event, and checks what the handler never does: send
    # anything but a GET to Stripe, create or destroy a card row, send or
    # enqueue an email, or change the expiring email record.
    def follow(event, now: {})
      before = records
      requests = nil
      expect { requests = deliver(event, now: now) }
        .not_to(change { [Tang::Card.count, ActionMailer::Base.deliveries.count, enqueued_jobs.size] })
      expect(requests.map(&:first).uniq).to eq([:get])
      expect(records).to eq(before)
      requests
    end

    # The subscription as Stripe has it for a run: renewing on 2 February
    # 2027 and charging the customer's default source.
    def stripe_renews_with(stripe_card)
      record_stripe_requests do |method, path, _params, data|
        next data unless method == :get && path.start_with?('/v1/subscriptions/')

        data.merge(status: 'active', cancel_at_period_end: false, cancel_at: nil, pause_collection: nil,
                   current_period_end: Time.utc(2027, 2, 2).to_i, default_payment_method: nil, default_source: nil,
                   customer: { id: stripe_customer.id, object: 'customer',
                               invoice_settings: { default_payment_method: nil }, default_source: stripe_card.to_hash })
      end
    end

    def emails
      ActionMailer::Base.deliveries.count
    end

    it "points the saved card at Stripe's new default, on the same row, with one GET" do
      added = stripe_card(exp_month: 3, exp_year: 2029)
      event = default_changed(added.id)

      requests = follow(event)

      expect(details(card)).to eq([added.id, 3, 2029, '1881', 'Discover'])
      expect(customer.cards.count).to eq(1)
      expect(requests).to eq([event_read(event), customer_read])
    end

    it 'lets a run find a new default card that expires before a renewal inside the lead time' do
      card.update_columns(exp_year: 2030)
      create_stripe_backed_subscription(stripe_helper, customer: customer)
      requests = record_stripe_requests
      expect(Tang::NotifyExpiringCards.call(now: run_at).considered).to eq(0)
      expect(requests).to be_empty

      added = stripe_card(exp_month: 1, exp_year: 2027)
      follow(default_changed(added.id))
      stripe_renews_with(added)

      expect { Tang::NotifyExpiringCards.call(now: run_at) }.to change { emails }.by(1)
      expect { Tang::NotifyExpiringCards.call(now: run_at) }.not_to(change { emails })
    end

    it 'lets a run warn about a new default card with the expiry of a card already warned about' do
      card.update_columns(expiring_email_exp_month: 1, expiring_email_exp_year: 2027,
                          expiring_email_sent_at: Time.utc(2027, 1, 10), expiring_email_card_stripe_id: card.stripe_id)
      create_stripe_backed_subscription(stripe_helper, customer: customer)
      added = stripe_card(exp_month: 1, exp_year: 2027)
      follow(default_changed(added.id))
      stripe_renews_with(added)

      expect { Tang::NotifyExpiringCards.call(now: run_at) }.to change { emails }.by(1)
      expect(ActionMailer::Base.deliveries.last.body.encoded).to include('1881')
      expect(card.reload.expiring_email_card_stripe_id).to eq(added.id)
      expect { Tang::NotifyExpiringCards.call(now: run_at) }.not_to(change { emails })
    end

    ['fail', nil].each do |check|
      it "gives the row the new default card's CVC check when it is #{check.inspect}" do
        card.update_columns(cvc_check: 'pass')
        added = stripe_card(exp_month: 3, exp_year: 2029)

        follow(default_changed(added.id), now: { default_source: { cvc_check: check } })

        expect(card.reload.slice(:stripe_id, :cvc_check).values).to eq([added.id, check])
      end
    end

    it 'reads Stripe again when another event repoints the row while Stripe is read' do
      named = stripe_card(exp_month: 5, exp_year: 2028, last4: '3333')
      newer = stripe_card(exp_month: 6, exp_year: 2029, last4: '4444', brand: 'Visa')
      event = default_changed(named.id)
      allow(Stripe::Webhook).to receive(:construct_event).and_return(event)
      # The first read of the customer stands in for an overlapping handler:
      # the row is pointed at the named card while Stripe answers with newer.
      requests = record_stripe_requests do |method, path, _params, data|
        if method == :get && path == customer_read[1] && requests.one? { |r| r[1] == path }
          Tang::Card.find(card.id).sync_from_stripe(named)
        end
        data
      end

      post '/stripe_event', params: { id: event.id }

      expect(response.code).to eq('200')
      expect(details(card)).to eq([newer.id, 6, 2029, '4444', 'Visa'])
      expect(requests).to eq([event_read(event), customer_read, customer_read])
    end

    it 'follows the default Stripe has now, not the one the event names' do
      named = stripe_card(exp_month: 5, exp_year: 2028, last4: '3333')
      newer = stripe_card(exp_month: 6, exp_year: 2029, last4: '4444', brand: 'Visa')

      follow(default_changed(named.id))

      expect(details(card)).to eq([newer.id, 6, 2029, '4444', 'Visa'])
    end

    it 'brings the details up to date and keeps the id when the default is the saved card' do
      follow(default_changed(card.stripe_id, previous: { default_source: nil }), now: { default_source: renewed })

      expect(details(card)).to eq([card.stripe_id, 1, 2030, '1881', 'Discover'])
    end

    it 'leaves the row a save wrote as it is when the event that save causes arrives' do
      token = stripe_helper.generate_card_token(last4: '1881', exp_month: 7, exp_year: 2031)
      saved = Tang::SaveCard.call(customer, token)
      expect(saved.errors).to be_empty
      before = card.reload.attributes

      follow(default_changed(saved.stripe_id))

      expect(customer.cards.count).to eq(1)
      expect(card.reload.attributes).to eq(before)
      expect(card.stripe_id).not_to eq(stripe_customer.default_source)
    end

    {
      'a change that is not the default source' => -> { default_changed('card_x', previous: { email: 'a@b.co' }) },
      'a customer the host does not know' => -> { default_changed('card_x', customer_id: 'cus_unknown') },
      'a customer with no saved card' => lambda {
        other = Stripe::Customer.create(source: stripe_helper.generate_card_token)
        FactoryBot.create(:customer, stripe_id: other.id)
        default_changed(other.default_source, customer_id: other.id)
      }
    }.each do |change, build|
      it "reads nothing and changes nothing for #{change}" do
        event = instance_exec(&build)
        stripe_card(exp_month: 3, exp_year: 2029)
        before = Tang::Card.order(:id).map(&:attributes)

        requests = follow(event)

        expect(Tang::Card.order(:id).map(&:attributes)).to eq(before)
        expect(requests).to eq([event_read(event)])
      end
    end

    {
      'no default source' => { default_source: nil },
      'a default that is not a card' => { default_source: { object: 'bank_account' } },
      'a deleted customer' => { deleted: true }
    }.each do |answer, now|
      it "changes nothing when Stripe returns #{answer}" do
        event = default_changed(stripe_card(exp_month: 3, exp_year: 2029).id)
        before = card.reload.attributes

        requests = follow(event, now: now)

        expect(card.reload.attributes).to eq(before)
        expect(requests).to eq([event_read(event), customer_read])
      end
    end

    it 'changes nothing for a customer Stripe no longer has' do
      customer.update_columns(stripe_id: 'cus_gone')
      before = card.reload.attributes

      follow(default_changed('card_x', customer_id: 'cus_gone'))

      expect(card.reload.attributes).to eq(before)
    end
  end
end
