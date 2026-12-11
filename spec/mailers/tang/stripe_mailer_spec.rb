require 'rails_helper'

module Tang
  RSpec.describe StripeMailer, type: :mailer do
    before { StripeMock.start }
    after { StripeMock.stop }

    describe 'admin_dispute_created' do
      it 'should send a dispute notification' do
        charge = FactoryBot.create(:charge)

        event = StripeMock.mock_webhook_event('charge.dispute.created', charge: charge.stripe_id)

        dispute = event.data.object
        dispute_charge = Charge.find_by(stripe_id: dispute.charge)

        mail = StripeMailer.admin_dispute_created(dispute_charge)
        expect(mail.subject).to eq "Dispute created on charge #{charge.stripe_id}"
      end
    end

    describe 'admin_payment_succeeded' do
      it 'should send a payment succeeded notification' do
        charge = FactoryBot.create(:charge)
        mail = StripeMailer.admin_payment_succeeded(charge)
        expect(mail.subject).to eq 'Woo! Charge succeeded!'
      end
    end

    describe 'customer_payment_succeeded' do
      it 'should send a receipt' do
        charge = FactoryBot.create(:charge)
        mail = StripeMailer.customer_payment_succeeded(charge)
        expect(mail.subject).to eq 'Thank you!'
      end
    end

    describe 'customer_card_expiring' do
      let(:subscription) { FactoryBot.create(:subscription) }
      let(:next_charge_at) { Time.zone.local(2031, 3, 14, 9, 0) }
      let(:expires_on) { 2.months.from_now.to_date }
      let!(:card) do
        FactoryBot.create(:card, customer: subscription.customer, brand: 'Visa', last4: '4242',
                                 exp_month: expires_on.month, exp_year: expires_on.year)
      end

      it 'mails the customer the card, its expiry, the next charge and the card page' do
        mail = StripeMailer.customer_card_expiring(subscription, next_charge_at)
        body = mail.body.encoded

        expect(mail.to).to eq [subscription.customer.email]
        expect(mail.subject).to eq 'Your card is expiring'
        expect(body).to include 'Visa ending in 4242'
        expect(body).to include expires_on.strftime('%B %Y')
        expect(body).to include 'March 14, 2031'
        expect(body).to include 'http://localhost:3000/account/card'
      end

      it 'speaks of an expiry still to come in the future tense' do
        body = StripeMailer.customer_card_expiring(subscription, next_charge_at).body.encoded

        expect(body).to include "expires at the end of #{expires_on.strftime('%B %Y')}"
        expect(body).not_to include 'expired'
      end

      it 'speaks of an expiry already past in the past tense' do
        expired_on = 2.months.ago.to_date
        card.update!(exp_month: expired_on.month, exp_year: expired_on.year)

        body = StripeMailer.customer_card_expiring(subscription, next_charge_at).body.encoded

        expect(body).to include "expired at the end of #{expired_on.strftime('%B %Y')}"
        expect(body).not_to include 'expires at'
      end

      it 'sends nothing to a customer with no email address' do
        subscription.customer.update_column(:email, '')

        mail = StripeMailer.customer_card_expiring(subscription, next_charge_at)

        expect(mail.message).to be_a ActionMailer::Base::NullMail
        expect { mail.deliver_now }.not_to(change { ActionMailer::Base.deliveries.count })
      end

      it 'sends nothing to a customer with no card' do
        card.delete

        mail = StripeMailer.customer_card_expiring(subscription, next_charge_at)

        expect(mail.message).to be_a ActionMailer::Base::NullMail
        expect { mail.deliver_now }.not_to(change { ActionMailer::Base.deliveries.count })
      end

      context 'with the card the run checked' do
        let(:other_on) { 5.months.from_now.to_date }

        def checked(saved:, **values)
          { 'stripe_id' => card.stripe_id, 'brand' => 'Visa', 'last4' => '4242', 'exp_month' => expires_on.month,
            'exp_year' => expires_on.year, 'saved' => saved }.merge(values.stringify_keys)
        end

        it 'renders the checked card, not the saved one, when they differ' do
          other = checked(saved: false, stripe_id: 'pm_other', brand: 'MasterCard', last4: '4444',
                          exp_month: other_on.month, exp_year: other_on.year)

          body = StripeMailer.customer_card_expiring(subscription, next_charge_at, other).body.encoded

          expect(body).to include 'MasterCard ending in 4444'
          expect(body).to include other_on.strftime('%B %Y')
          expect(body).not_to include '4242'
        end

        it 'sends when the saved card is still the one checked' do
          mail = StripeMailer.customer_card_expiring(subscription, next_charge_at, checked(saved: true))

          expect(mail.to).to eq [subscription.customer.email]
          expect(mail.body.encoded).to include 'Visa ending in 4242'
        end

        it 'sends nothing when the saved card checked has since been replaced' do
          card.update!(stripe_id: 'card_replacement', last4: '1881', exp_year: other_on.year + 3)

          mail = StripeMailer.customer_card_expiring(subscription, next_charge_at, checked(saved: true))

          expect(mail.message).to be_a ActionMailer::Base::NullMail
        end
      end

      context 'when the host translates the subject' do
        let(:key) { 'tang.stripe_mailer.customer_card_expiring.subject' }

        def store_subject(text)
          I18n.backend.store_translations(:en, tang: { stripe_mailer: { customer_card_expiring: { subject: text } } })
        end

        around do |example|
          original = I18n.t(key)
          store_subject('Check your card')
          example.run
        ensure
          store_subject(original)
        end

        it 'reads the subject from I18n' do
          mail = StripeMailer.customer_card_expiring(subscription, next_charge_at)
          expect(mail.subject).to eq 'Check your card'
        end
      end
    end
  end
end
