require 'rails_helper'

module Tang
  describe CancelSubscription do
    let(:stripe_helper) { StripeMock.create_test_helper }
    before { StripeMock.start }
    after { StripeMock.stop }

    let!(:subscription) { create_stripe_backed_subscription(stripe_helper) }
    let(:details) { { feedback: 'too_expensive', comment: 'Over budget this year' } }

    # stripe-ruby-mock leaves cancel_at empty on a period-end cancel; Stripe
    # sets it to the end of the current period.
    def stripe_sets_cancel_at(method, _path, params, data)
      return data unless method == :post && params[:cancel_at_period_end] == true

      data.merge(cancel_at: data[:current_period_end])
    end

    context 'with no options' do
      it 'retrieves and deletes the Stripe subscription, as before' do
        requests = record_stripe_requests
        CancelSubscription.call(subscription)

        expect(requests).to eq([
                                 [:get, "/v1/subscriptions/#{subscription.stripe_id}", {}],
                                 [:delete, "/v1/subscriptions/#{subscription.stripe_id}", {}]
                               ])
        expect(Stripe::Subscription.retrieve(subscription.stripe_id).status).to eq('canceled')
        expect(subscription.errors).to be_empty
      end

      it 'passes the cancellation details to Stripe' do
        requests = record_stripe_requests
        CancelSubscription.call(subscription, cancellation_details: details)

        expect(requests.last).to eq([:delete, "/v1/subscriptions/#{subscription.stripe_id}",
                                     { cancellation_details: details }])
      end
    end

    context 'with at_period_end: true' do
      it 'sets cancel_at_period_end in Stripe and stores the date Stripe returns' do
        requests = record_stripe_requests { |*args| stripe_sets_cancel_at(*args) }
        period_end = Stripe::Subscription.retrieve(subscription.stripe_id).current_period_end

        CancelSubscription.call(subscription, at_period_end: true)

        expect(requests.last).to eq([:post, "/v1/subscriptions/#{subscription.stripe_id}",
                                     { cancel_at_period_end: true }])
        expect(Stripe::Subscription.retrieve(subscription.stripe_id).cancel_at_period_end).to be true
        subscription.reload
        expect(subscription.cancel_at).to eq(Time.zone.at(period_end))
        expect(subscription.status).to eq('active')
        expect(subscription).to be_cancel_pending
      end

      it 'passes the cancellation details to Stripe' do
        requests = record_stripe_requests { |*args| stripe_sets_cancel_at(*args) }
        CancelSubscription.call(subscription, at_period_end: true, cancellation_details: details)

        expect(requests.last).to eq([:post, "/v1/subscriptions/#{subscription.stripe_id}",
                                     { cancel_at_period_end: true, cancellation_details: details }])
      end

      it 'makes no other Stripe request' do
        requests = record_stripe_requests { |*args| stripe_sets_cancel_at(*args) }
        CancelSubscription.call(subscription, at_period_end: true)

        expect(requests.length).to eq(1)
      end
    end

    context 'when Stripe refuses' do
      let(:subscription) { FactoryBot.create(:subscription) }

      it 'adds the error to the subscription and raises nothing, cancelling now' do
        expect { CancelSubscription.call(subscription) }.not_to raise_error
        expect(subscription.errors[:base]).not_to be_empty
      end

      it 'adds the error to the subscription and raises nothing, cancelling at period end' do
        expect { CancelSubscription.call(subscription, at_period_end: true) }.not_to raise_error
        expect(subscription.errors[:base]).not_to be_empty
        expect(subscription.reload.cancel_at).to be_nil
      end
    end
  end
end
