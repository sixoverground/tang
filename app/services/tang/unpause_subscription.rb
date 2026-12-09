module Tang
  class UnpauseSubscription
    # Clears pause_collection. With bill_now: true the billing cycle also
    # restarts now with no proration, so the customer is charged at once.
    # metadata, when given, goes in the same request. A subscription that is
    # not paused is left alone, and no Stripe request is made.
    def self.call(subscription, bill_now: false, metadata: nil)
      return subscription unless subscription.paused?

      params = { pause_collection: '', metadata: metadata.presence }.compact
      params.merge!(billing_cycle_anchor: 'now', proration_behavior: 'none') if bill_now
      subscription.assign_stripe_pause(Stripe::Subscription.update(subscription.stripe_id, params))
      subscription.save
      subscription
    rescue Stripe::StripeError => e
      subscription.errors.add(:base, :invalid, message: e.message)
      subscription
    end
  end
end
