require 'rails_helper'

module Tang
  describe PauseSubscription do
    let(:stripe_helper) { StripeMock.create_test_helper }
    before { StripeMock.start }
    after { StripeMock.stop }

    let!(:subscription) { create_stripe_backed_subscription(stripe_helper) }
    let(:resumes_at) { 2.months.from_now.change(usec: 0) }

    def pause(**options)
      requests = record_stripe_requests { |*args| stripe_keeps_pause_collection(*args) }
      PauseSubscription.call(subscription, **options)
      requests
    end

    it 'sends pause_collection with the behavior and resumes_at given, and stores both' do
      requests = pause(resumes_at: resumes_at, behavior: 'keep_as_draft')

      expect(requests).to eq([[:post, "/v1/subscriptions/#{subscription.stripe_id}",
                               { pause_collection: { behavior: 'keep_as_draft', resumes_at: resumes_at.to_i } }]])
      subscription.reload
      expect(subscription.pause_behavior).to eq('keep_as_draft')
      expect(subscription.pause_resumes_at).to eq(resumes_at)
      expect(subscription).to be_paused
      expect(subscription.errors).to be_empty
    end

    it 'voids by default and sends resumes_at empty for an open-ended pause' do
      requests = pause(resumes_at: nil)

      expect(requests.last.last).to eq(pause_collection: { behavior: 'void', resumes_at: '' })
      subscription.reload
      expect(subscription.pause_behavior).to eq('void')
      expect(subscription.pause_resumes_at).to be_nil
      expect(subscription).to be_paused
    end

    it 'clears the resume date when a dated pause becomes open-ended' do
      pause(resumes_at: resumes_at)
      expect(subscription.reload.pause_resumes_at).to eq(resumes_at)

      requests = pause(resumes_at: nil)

      expect(requests.last.last[:pause_collection]).to eq(behavior: 'void', resumes_at: '')
      subscription.reload
      expect(subscription.pause_resumes_at).to be_nil
      expect(subscription).to be_paused
    end

    it 'sends metadata in the same request when given, and none otherwise' do
      with_metadata = pause(resumes_at: resumes_at, metadata: { reason: 'seasonal' })
      expect(with_metadata.length).to eq(1)
      expect(with_metadata.last.last[:metadata]).to eq(reason: 'seasonal')

      expect(pause(resumes_at: resumes_at).last.last).not_to have_key(:metadata)
    end

    it 'changes neither the status nor cancel_at' do
      cancel_at = 1.month.from_now.change(usec: 0)
      subscription.update!(cancel_at: cancel_at)

      pause(resumes_at: resumes_at)

      subscription.reload
      expect(subscription.status).to eq('active')
      expect(subscription.cancel_at).to eq(cancel_at)
    end

    context 'when Stripe refuses' do
      let!(:subscription) { FactoryBot.create(:subscription) }

      it 'adds the error to the subscription, stores no pause, and raises nothing' do
        expect { PauseSubscription.call(subscription, resumes_at: resumes_at) }.not_to raise_error
        expect(subscription.errors[:base]).not_to be_empty
        expect(subscription.reload).not_to be_paused
      end
    end
  end
end
