module Tang
  class StripeMailer < ApplicationMailer
    helper Tang::ApplicationHelper
    default from: Tang.admin_email

    CHECKED_FIELDS = %w[stripe_id brand last4 exp_month exp_year].freeze
    UNCHANGED_FIELDS = %w[stripe_id exp_month exp_year].freeze

    def admin_dispute_created(charge)
      @charge = charge
      mail(to: Tang.admin_email, subject: "Dispute created on charge #{@charge.stripe_id}")
    end

    def admin_payment_succeeded(charge)
      @charge = charge
      mail(to: Tang.admin_email, subject: 'Woo! Charge succeeded!')
    end

    def admin_payment_failed(charge)
      @charge = charge
      mail(to: Tang.admin_email, subject: 'Oh no! Charge failed!')
    end

    def customer_payment_succeeded(charge)
      @receipt = charge
      return unless @receipt.customer.present?

      mail(to: @receipt.customer.email, subject: 'Thank you!')
    end

    def customer_payment_failed(charge)
      @charge = charge
      return unless @charge.customer.present?

      mail(to: @charge.customer.email, subject: 'Oops! Your payment could not be processed.')
    end

    # The subject is tang.stripe_mailer.customer_card_expiring.subject in I18n.
    # checked is the card the run decided on: stripe_id, brand, last4,
    # exp_month, exp_year, and saved when it is the customer's saved card.
    # Without it, the email is about the saved card.
    def customer_card_expiring(subscription, next_charge_at, checked = nil)
      @subscription = subscription
      @customer = subscription&.customer
      @card = checked ? checked_card(checked) : @customer&.card
      @next_charge_at = next_charge_at
      return if @customer&.email.blank? || @card.blank?

      @card_expires_on = Date.new(@card.exp_year, @card.exp_month, 1).end_of_month
      @card_expired = @card_expires_on < Date.current
      mail(to: @customer.email)
    end

    private

    # The checked card, or nil when it was the saved card and the saved card
    # has changed since, so no warning goes out about a card it did not check.
    def checked_card(checked)
      card = Card.new(checked.stringify_keys.slice(*CHECKED_FIELDS))
      return card unless checked.stringify_keys['saved']

      saved = @customer&.card
      card if saved && saved.slice(*UNCHANGED_FIELDS) == card.slice(*UNCHANGED_FIELDS)
    end
  end
end
