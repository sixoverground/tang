require 'rails_helper'

module Tang
  describe FailInvoice do
    let(:stripe_helper) { StripeMock.create_test_helper }
    let(:subscription) { create_stripe_backed_subscription(stripe_helper) }
    let(:invoice) { FactoryBot.create(:invoice, customer: subscription.customer, subscription: subscription) }
    before { StripeMock.start }
    after { StripeMock.stop }

    def stripe_invoice
      stripe_charge = Stripe::Charge.create(amount: 1000, currency: 'usd', source: stripe_helper.generate_card_token)
      StripeMock.mock_webhook_event('invoice.payment_failed', id: invoice.stripe_id,
                                                              subscription: subscription.stripe_id,
                                                              charge: stripe_charge.id).data.object
    end

    { 'trialing' => 'past_due', 'active' => 'past_due', 'past_due' => 'past_due',
      'canceled' => 'canceled', 'unpaid' => 'unpaid' }.each do |status, after|
      it "records the charge and leaves a #{status} subscription #{after}" do
        subscription.update_column(:status, status)
        failed = stripe_invoice

        charge = FailInvoice.call(failed)

        expect(charge).to eq(invoice.charges.find_by(stripe_id: failed.charge))
        expect(subscription.reload.status).to eq(after)
      end
    end
  end
end
