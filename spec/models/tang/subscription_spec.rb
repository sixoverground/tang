require 'rails_helper'

module Tang
  RSpec.describe Subscription, type: :model do
    let(:stripe_helper) { StripeMock.create_test_helper }
    before { StripeMock.start }
    after { StripeMock.stop }

    it 'has a valid factory' do
      expect(FactoryBot.create(:subscription)).to be_valid
    end

    it 'is invalid without a stripe_id' do
      expect(FactoryBot.build(:subscription, stripe_id: nil)).to be_invalid
    end

    it 'is invalid without a customer' do
      expect(FactoryBot.build(:subscription, customer: nil)).to be_invalid
    end

    it 'is invalid without a plan' do
      expect(FactoryBot.build(:subscription, plan: nil)).to be_invalid
    end

    it 'has a period start' do
      expect(FactoryBot.create(:subscription).period_start).to be <= Time.now
    end

    # it 'matches its invoice period start' do
    #   invoice = FactoryBot.create(:invoice)
    #   expect(invoice.subscription.period_start).to eq(invoice.period_start)
    # end

    it 'has a period end' do
      expect(FactoryBot.create(:subscription).period_end).to be >= Time.now
    end

    it 'has a stripe trial end' do
      trial_end = Time.now + 30.days
      expect(FactoryBot.create(:subscription, trial_end: trial_end).stripe_trial_end).to eq(trial_end.to_i)
    end

    it 'can have a stripe trial end of now' do
      subscription = FactoryBot.create(:subscription)
      subscription.end_trial_now = true
      expect(subscription.stripe_trial_end).to eq('now')
    end

    describe '#cancel_pending?' do
      it 'is true with a cancel_at on a subscription that has not ended' do
        expect(FactoryBot.build(:subscription, cancel_at: 1.month.from_now)).to be_cancel_pending
      end

      it 'is false without a cancel_at' do
        expect(FactoryBot.build(:subscription)).not_to be_cancel_pending
      end

      it 'is false once the subscription is canceled' do
        expect(FactoryBot.build(:subscription, cancel_at: 1.day.ago, status: 'canceled')).not_to be_cancel_pending
      end
    end

    it 'is paused while pause_behavior is set on a subscription that has not been canceled' do
      expect(FactoryBot.build(:subscription, pause_behavior: 'void')).to be_paused
      expect(FactoryBot.build(:subscription, pause_resumes_at: 1.month.from_now)).not_to be_paused
      expect(FactoryBot.build(:subscription, pause_behavior: 'void', status: 'canceled')).not_to be_paused
    end

    describe 'the Stripe sync on update' do
      let!(:subscription) { create_stripe_backed_subscription(stripe_helper) }

      it 'makes no Stripe request when only the pause columns change' do
        requests = record_stripe_requests
        subscription.update!(pause_behavior: 'void', pause_resumes_at: 1.month.from_now)
        expect(requests).to be_empty
      end

      it 'makes no Stripe request when only the status changes' do
        requests = record_stripe_requests
        subscription.update!(status: 'past_due')
        expect(requests).to be_empty
      end

      it 'makes no Stripe request when only cancel_at changes' do
        requests = record_stripe_requests
        subscription.update!(cancel_at: 1.month.from_now)
        expect(requests).to be_empty
      end

      it 'makes no Stripe request when only canceled_at changes' do
        requests = record_stripe_requests
        subscription.update!(canceled_at: Time.zone.now)
        expect(requests).to be_empty
      end

      it 'still updates Stripe when the plan changes' do
        plan = FactoryBot.create(:premium_plan)
        requests = record_stripe_requests
        subscription.update!(plan: plan)
        expect(requests.map(&:first)).to include(:post)
        expect(Stripe::Subscription.retrieve(subscription.stripe_id).plan.id).to eq(plan.stripe_id)
      end

      it 'still updates Stripe when the quantity changes' do
        requests = record_stripe_requests
        subscription.update!(quantity: 3)
        expect(requests.map(&:first)).to include(:post)
      end

      it 'still updates Stripe when the trial is ended now' do
        requests = record_stripe_requests
        subscription.end_trial_now = true
        subscription.save!
        expect(requests.map(&:first)).to include(:post)
      end
    end

    describe '#mark_canceled!' do
      it 'cancels the record without a Stripe request' do
        subscription = create_stripe_backed_subscription(stripe_helper)
        requests = record_stripe_requests
        subscription.mark_canceled!
        expect(subscription.reload).to be_canceled
        expect(requests).to be_empty
      end
    end
  end
end
