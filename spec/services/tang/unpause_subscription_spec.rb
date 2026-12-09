require 'rails_helper'

module Tang
  describe UnpauseSubscription do
    let(:stripe_helper) { StripeMock.create_test_helper }
    before { StripeMock.start }
    after { StripeMock.stop }

    let!(:subscription) do
      create_stripe_backed_subscription(stripe_helper, pause_behavior: 'void', pause_resumes_at: 1.month.from_now)
    end

    def unpause(**options)
      requests = record_stripe_requests { |*args| stripe_keeps_pause_collection(*args) }
      UnpauseSubscription.call(subscription, **options)
      requests
    end

    it 'clears pause_collection in Stripe and both columns, without resetting the billing cycle' do
      requests = unpause

      expect(requests).to eq([[:post, "/v1/subscriptions/#{subscription.stripe_id}", { pause_collection: '' }]])
      subscription.reload
      expect(subscription.pause_behavior).to be_nil
      expect(subscription.pause_resumes_at).to be_nil
      expect(subscription).not_to be_paused
      expect(subscription.errors).to be_empty
    end

    it 'with bill_now: true also resets the billing cycle anchor with no proration' do
      requests = unpause(bill_now: true)

      expect(requests).to eq([[:post, "/v1/subscriptions/#{subscription.stripe_id}",
                               { pause_collection: '', billing_cycle_anchor: 'now', proration_behavior: 'none' }]])
      expect(subscription.reload).not_to be_paused
    end

    it 'sends metadata in the same request when given' do
      requests = unpause(metadata: { resumed_by: 'customer' })

      expect(requests).to eq([[:post, "/v1/subscriptions/#{subscription.stripe_id}",
                               { pause_collection: '', metadata: { resumed_by: 'customer' } }]])
    end

    context 'with no pause' do
      let!(:subscription) { create_stripe_backed_subscription(stripe_helper) }

      it 'is a no-op that makes no error and no Stripe request' do
        expect(unpause(bill_now: true)).to be_empty
        expect(subscription.errors).to be_empty
      end
    end

    context 'when Stripe refuses' do
      let!(:subscription) { FactoryBot.create(:subscription, pause_behavior: 'void') }

      it 'adds the error to the subscription, keeps the pause, and raises nothing' do
        expect { UnpauseSubscription.call(subscription) }.not_to raise_error
        expect(subscription.errors[:base]).not_to be_empty
        expect(subscription.reload).to be_paused
      end
    end
  end
end
