require 'rails_helper'

module Tang
  RSpec.describe ImportSubscriptionsJob, type: :job do
    before { StripeMock.start }
    after { StripeMock.stop }

    describe '#import_subscription' do
      let(:customer) { FactoryBot.create(:customer, stripe_id: 'cus_import') }
      let(:plan) { FactoryBot.create(:plan) }
      let(:cancel_at) { 1.month.from_now.change(usec: 0) }
      let(:canceled_at) { Time.zone.now.change(usec: 0) }

      def stripe_subscription(**fields)
        Stripe::Subscription.construct_from(
          {
            id: 'sub_import', customer: customer.stripe_id, plan: { id: plan.stripe_id },
            status: 'active', quantity: 1, application_fee_percent: nil, trial_end: nil,
            discount: nil, cancel_at: nil, canceled_at: nil
          }.merge(fields)
        )
      end

      def import(stripe_subscription)
        ImportSubscriptionsJob.new.import_subscription(stripe_subscription)
        Subscription.find_by(stripe_id: stripe_subscription.id)
      end

      context 'with a new subscription' do
        it 'stores the cancel dates Stripe has, so the cancel is pending' do
          subscription = import(stripe_subscription(cancel_at: cancel_at.to_i, canceled_at: canceled_at.to_i))

          expect(subscription.cancel_at).to eq(cancel_at)
          expect(subscription.canceled_at).to eq(canceled_at)
          expect(subscription).to be_cancel_pending
        end

        it 'leaves the dates empty when Stripe has none' do
          subscription = import(stripe_subscription)

          expect(subscription.cancel_at).to be_nil
          expect(subscription.canceled_at).to be_nil
          expect(subscription).not_to be_cancel_pending
        end
      end

      context 'with an existing subscription' do
        it 'stores the cancel dates Stripe has, and makes no Stripe request' do
          existing = FactoryBot.create(:subscription, stripe_id: 'sub_import', customer: customer, plan: plan)
          requests = record_stripe_requests

          subscription = import(stripe_subscription(cancel_at: cancel_at.to_i, canceled_at: canceled_at.to_i))

          expect(subscription.id).to eq(existing.id)
          expect(subscription.cancel_at).to eq(cancel_at)
          expect(subscription.canceled_at).to eq(canceled_at)
          expect(subscription).to be_cancel_pending
          expect(requests).to be_empty
        end

        it 'clears dates that Stripe no longer has' do
          FactoryBot.create(:subscription, stripe_id: 'sub_import', customer: customer, plan: plan,
                                           cancel_at: cancel_at, canceled_at: canceled_at)

          subscription = import(stripe_subscription)

          expect(subscription.cancel_at).to be_nil
          expect(subscription.canceled_at).to be_nil
        end

        it 'is then resumed in Stripe rather than skipped' do
          FactoryBot.create(:subscription, stripe_id: 'sub_import', customer: customer, plan: plan)
          subscription = import(stripe_subscription(cancel_at: cancel_at.to_i, canceled_at: canceled_at.to_i))
          requests = record_stripe_requests

          ResumeSubscription.call(subscription)

          expect(requests).to eq([[:post, '/v1/subscriptions/sub_import', { cancel_at_period_end: false }]])
        end
      end

      context 'with a pause in Stripe' do
        let(:paused) { stripe_subscription(pause_collection: { behavior: 'void', resumes_at: cancel_at.to_i }) }

        it 'stores it on a new subscription, so it reads as paused' do
          subscription = import(paused)

          expect(subscription.pause_behavior).to eq('void')
          expect(subscription.pause_resumes_at).to eq(cancel_at)
          expect(subscription).to be_paused
        end

        it 'stores and then clears it on an existing subscription, and makes no Stripe request' do
          existing = FactoryBot.create(:subscription, stripe_id: 'sub_import', customer: customer, plan: plan)
          requests = record_stripe_requests

          expect(import(paused).id).to eq(existing.id)
          expect(existing.reload).to be_paused
          expect(import(stripe_subscription(pause_collection: nil))).not_to be_paused
          expect(existing.reload.pause_resumes_at).to be_nil
          expect(requests).to be_empty
        end
      end
    end
  end
end
