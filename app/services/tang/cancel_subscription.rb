module Tang
  class CancelSubscription
    # Cancels now by default. With at_period_end: true the subscription keeps
    # its status and ends when its current period does; the date Stripe
    # returns is stored in cancel_at. cancellation_details (feedback, comment)
    # is passed to Stripe in either mode.
    def self.call(subscription, at_period_end: false, cancellation_details: nil)
      params = cancellation_details.present? ? { cancellation_details: cancellation_details } : {}
      begin
        at_period_end ? cancel_at_period_end(subscription, params) : cancel_now(subscription, params)
      rescue Stripe::StripeError => e
        subscription.errors.add(:base, :invalid, message: e.message)
      end
      subscription
    end

    def self.cancel_now(subscription, params)
      s = Stripe::Subscription.retrieve(subscription.stripe_id)
      s.delete(params)
    end

    def self.cancel_at_period_end(subscription, params)
      s = Stripe::Subscription.update(subscription.stripe_id, { cancel_at_period_end: true }.merge(params))
      subscription.assign_stripe_cancellation(s)
      subscription.save
    end

    private_class_method :cancel_now, :cancel_at_period_end
  end
end
