require 'rails_helper'

module Tang
  describe ResumeSubscription do
    let(:stripe_helper) { StripeMock.create_test_helper }
    before { StripeMock.start }
    after { StripeMock.stop }

    let!(:subscription) { create_stripe_backed_subscription(stripe_helper) }

    context 'with a pending cancel' do
      before do
        Stripe::Subscription.update(subscription.stripe_id, cancel_at_period_end: true)
        subscription.update!(cancel_at: 1.month.from_now, canceled_at: Time.zone.now)
      end

      it 'sets cancel_at_period_end false in Stripe and clears the dates' do
        requests = record_stripe_requests
        ResumeSubscription.call(subscription)

        expect(requests).to eq([[:post, "/v1/subscriptions/#{subscription.stripe_id}",
                                 { cancel_at_period_end: false }]])
        expect(Stripe::Subscription.retrieve(subscription.stripe_id).cancel_at_period_end).to be false
        subscription.reload
        expect(subscription.cancel_at).to be_nil
        expect(subscription.canceled_at).to be_nil
        expect(subscription).not_to be_cancel_pending
        expect(subscription.errors).to be_empty
      end
    end

    context 'with no pending cancel' do
      it 'is a no-op that makes no error and no Stripe request' do
        requests = record_stripe_requests

        expect { ResumeSubscription.call(subscription) }.not_to raise_error
        expect(requests).to be_empty
        expect(subscription.errors).to be_empty
      end
    end

    context 'when Stripe refuses' do
      let!(:subscription) { FactoryBot.create(:subscription, cancel_at: 1.month.from_now) }

      it 'adds the error to the subscription, keeps cancel_at, and raises nothing' do
        expect { ResumeSubscription.call(subscription) }.not_to raise_error
        expect(subscription.errors[:base]).not_to be_empty
        expect(subscription.reload.cancel_at).to be_present
      end
    end
  end
end
