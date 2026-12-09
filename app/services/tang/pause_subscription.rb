module Tang
  class PauseSubscription
    # Pauses collection with Stripe's pause_collection. behavior is Stripe's
    # (void, keep_as_draft or mark_uncollectible), and resumes_at may be nil
    # for an open-ended pause, which sends resumes_at empty so Stripe clears
    # any date an earlier pause set. metadata, when given, goes in the same
    # request.
    # The status and cancel_at are left alone.
    def self.call(subscription, resumes_at:, behavior: 'void', metadata: nil)
      pause_collection = { behavior: behavior, resumes_at: resumes_at.present? ? resumes_at.to_i : '' }
      params = { pause_collection: pause_collection, metadata: metadata.presence }.compact
      subscription.assign_stripe_pause(Stripe::Subscription.update(subscription.stripe_id, params))
      subscription.save
      subscription
    rescue Stripe::StripeError => e
      subscription.errors.add(:base, :invalid, message: e.message)
      subscription
    end
  end
end
