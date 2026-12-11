module Tang
  # Points a customer's saved card at their default source as Stripe has it
  # now, one GET, on the same row, or brings its details up to date when it
  # is the same card. A customer with no saved card gets none and costs no
  # request. A default that is gone or is not a card, a deleted customer, and
  # a customer Stripe no longer has change nothing. Nothing is written to
  # Stripe, and the expiring email record is left as it is. When another
  # event repoints the row while Stripe is read, the write is refused, so the
  # row is reloaded and Stripe read again, at most ATTEMPTS times in all.
  class FollowDefaultSource
    ATTEMPTS = 3

    def self.call(customer)
      card = customer&.card
      ATTEMPTS.times do
        return false if card.nil?

        loaded = card.stripe_id
        source = default_card(Stripe::Customer.retrieve(id: customer.stripe_id, expand: ['default_source']))
        return true if source && card.sync_from_stripe(source)

        # Read again only for a row another event repointed meanwhile.
        card = Card.where(id: card.id).where.not(stripe_id: loaded).first
      end
      false
    rescue Stripe::InvalidRequestError => e
      raise unless e.http_status == 404
    end

    def self.default_card(stripe_customer)
      return nil if stripe_customer[:deleted]

      source = stripe_customer[:default_source]
      source if source.is_a?(Stripe::StripeObject) && source[:object] == 'card'
    end
  end
end
