require 'rails_helper'

module Tang
  describe CreateSubscription do
    let(:stripe_helper) { StripeMock.create_test_helper }
    before { StripeMock.start }
    after { StripeMock.stop }

    let(:plan) do
      FactoryBot.build(:plan).tap do |plan|
        product = stripe_helper.create_product
        stripe_helper.create_plan(id: plan.stripe_id, amount: plan.amount, product: product.id)
        plan.save!
      end
    end
    let(:customer) do
      stripe_customer = Stripe::Customer.create(email: 'paid@example.com', source: stripe_helper.generate_card_token)
      FactoryBot.create(:customer, stripe_id: stripe_customer.id)
    end

    # Saves the row the way PayInvoice does when Stripe's webhook arrives.
    def webhook_saves(stripe_id)
      Subscription.create!(stripe_id: stripe_id, customer: customer, plan: plan, status: 'active')
    end

    def expect_one_active_subscription(result)
      expect(result.errors).to be_blank
      expect(result).to be_persisted
      expect(result).to be_active
      expect(Subscription.where(customer_id: customer.id)).to eq([result])
      expect(customer.reload.active_until).to be_present
      expect(customer.card).to be_present
    end

    it 'saves the subscription' do
      expect_one_active_subscription(CreateSubscription.call(plan, customer, nil))
    end

    it 'uses the row the webhook saved before Stripe answered the create' do
      allow(Stripe::Subscription).to receive(:create).and_wrap_original do |create, *args|
        create.call(*args).tap { |stripe_subscription| webhook_saves(stripe_subscription.id) }
      end

      expect_one_active_subscription(CreateSubscription.call(plan, customer, nil))
    end

    it 'uses the row the webhook saved between the check and the validation' do
      allow_any_instance_of(Subscription).to receive(:activate!).and_wrap_original do |activate, *args|
        webhook_saves(activate.receiver.stripe_id)
        activate.call(*args)
      end

      expect_one_active_subscription(CreateSubscription.call(plan, customer, nil))
    end

    it 'uses the row the webhook saved between the validation and the insert' do
      # Saved after the check found nothing, and outside the savepoint the
      # refused insert rolls back, as the webhook's own connection would.
      checks = 0
      allow(CreateSubscription).to receive(:find_saved).and_wrap_original do |find_saved, subscription|
        found = find_saved.call(subscription)
        webhook_saves(subscription.stripe_id) if (checks += 1) == 1
        found
      end
      allow_any_instance_of(Subscription).to receive(:activate!).and_wrap_original do |activate, *_args|
        activate.receiver.status = 'active'
        activate.receiver.save!(validate: false)
      end

      expect_one_active_subscription(CreateSubscription.call(plan, customer, nil))
    end
  end
end
