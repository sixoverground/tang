module Tang
  class CreateSubscription
    def self.call(plan, customer, token)
      puts "CreateSubscription.call(#{plan}, #{customer}, #{token})"
      subscription = Subscription.new(
        plan: plan,
        customer: customer,
        coupon: customer.subscription_coupon
      )
      return subscription if plan.nil? || customer.nil?

      # Check for token presence.
      # A nil token will throw an error when calling create_stripe_subscription
      # because the customer does not have a payment method.
      return subscription if token.nil? && customer.stripe_id.blank?

      begin
        if customer.stripe_id.blank?
          # Create a new subscription and customer
          stripe_customer = create_stripe_customer(customer, token)
          customer.stripe_id = stripe_customer.id
        else
          # Update the payment method
          stripe_customer = update_stripe_customer(customer, token)
        end

        # Subscribe
        stripe_sub = create_stripe_subscription(customer, plan)

        # Save the subscription
        subscription.stripe_id = stripe_sub.id
        subscription.trial_end = DateTime.strptime(stripe_sub.trial_end.to_s, '%s') if stripe_sub.trial_end.present?
        subscription = save_subscription(subscription)

        # Save the payment method
        stripe_card = Stripe::Customer.retrieve_source(
          stripe_customer.id,
          stripe_customer.default_source
        )

        # Finalize customer with subscription and payment method
        finalize_customer(customer, subscription, stripe_card)
      rescue Stripe::StripeError => e
        subscription.errors.add(:base, :invalid, message: e.message)
      end
      subscription
    end

    # Stripe can deliver invoice.payment_succeeded before it has answered the
    # create request, and PayInvoice then saves this subscription first. That
    # row is the subscription, so it is used instead of saving a second one.
    def self.save_subscription(subscription)
      saved = find_saved(subscription) || save_new(subscription) || find_saved(subscription) || subscription
      saved.activate! if saved.persisted? && saved.may_activate?
      saved
    end

    def self.find_saved(subscription)
      Subscription.find_by(stripe_id: subscription.stripe_id)
    end

    # nil when the webhook saved the row since find_saved looked: the
    # uniqueness validation or, between that and the insert, the index refuses.
    def self.save_new(subscription)
      Subscription.transaction(requires_new: true) { subscription.activate! } ? subscription : nil
    rescue ActiveRecord::RecordNotUnique
      nil
    end

    def self.create_stripe_customer(customer, token)
      puts "create_stripe_customer(#{customer}, #{token})"
      if customer.coupon.present?
        Stripe::Customer.create(
          source: token,
          email: customer.email,
          coupon: customer.coupon.stripe_id
        )
      else
        Stripe::Customer.create(
          source: token,
          email: customer.email
        )
      end
    end

    def self.update_stripe_customer(customer, token)
      puts "update_stripe_customer(#{customer}, #{token})"
      # Update the payment method
      stripe_customer = Stripe::Customer.retrieve(customer.stripe_id)
      if token.present?
        stripe_customer.source = token
        stripe_customer.save
      end
      stripe_customer
    end

    def self.create_stripe_subscription(customer, plan)
      puts "create_stripe_subscription(#{customer}, #{plan})"
      if customer.subscription_coupon.present?
        Stripe::Subscription.create(
          customer: customer.stripe_id,
          plan: plan.stripe_id,
          coupon: customer.subscription_coupon.stripe_id
        )
      else
        Stripe::Subscription.create(
          customer: customer.stripe_id,
          plan: plan.stripe_id
        )
      end
    end

    def self.finalize_customer(customer, subscription, stripe_card)
      puts "finalize_customer(#{customer}, #{subscription}, #{stripe_card})"
      # Remove temporary coupon
      customer.subscription_coupon = nil
      # Save subscription data to customer
      customer.update_subscription_end(subscription)
      # Save the payment method
      customer.update_card_from_stripe(stripe_card)
    end
  end
end
