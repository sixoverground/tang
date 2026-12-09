module Tang
  class ResumeSubscription
    # Undoes a cancel at period end. A subscription with no pending cancel is
    # left alone, and no Stripe request is made.
    def self.call(subscription)
      return subscription unless subscription.cancel_pending?

      begin
        Stripe::Subscription.update(subscription.stripe_id, cancel_at_period_end: false)
        subscription.update(cancel_at: nil, canceled_at: nil)
      rescue Stripe::StripeError => e
        subscription.errors.add(:base, :invalid, message: e.message)
      end
      subscription
    end
  end
end
