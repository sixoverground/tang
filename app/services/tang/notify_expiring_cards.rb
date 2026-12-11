module Tang
  # Emails each customer whose card will have expired by their next charge,
  # when that charge is within Tang.card_expiring_lead_time, at most once per
  # card expiry. Local records only narrow the list: Stripe is read for each
  # customer before anything is sent, and decides. See "Expiring cards" in the
  # README.
  class NotifyExpiringCards
    RENEWING = %w[active trialing].freeze

    # Everything the rule needs, in one GET: the subscription, the customer,
    # and each place Stripe looks for the payment method to charge.
    EXPAND = %w[
      default_payment_method
      default_source
      customer.invoice_settings.default_payment_method
      customer.default_source
    ].freeze

    class UnexpandedObject < StandardError; end

    # Counts and customer ids only: no email address, name or card detail.
    Report = Struct.new(:dry_run, :considered, :card_fine, :skipped, :emailed_ids, :failures, keyword_init: true) do
      def emailed
        emailed_ids.size
      end

      def failed
        failures.size
      end

      def failed?
        failed.positive?
      end

      def to_s
        verb = dry_run ? 'Would email' : 'Emailed'
        [
          ('Dry run: nothing was sent or recorded.' if dry_run),
          "Considered: #{considered}",
          "#{verb}: #{emailed}",
          "Skipped, card fine: #{card_fine}",
          "Skipped, other: #{skipped}",
          "Failed: #{failed}",
          "#{verb} customers: #{emailed_ids.join(', ')}",
          "Failed customers: #{failures.map { |id, error| "#{id} (#{error})" }.join(', ')}"
        ].compact.join("\n")
      end
    end

    def self.call(now: Time.current, dry_run: false)
      new(now, dry_run).call
    end

    # A card is good through the last day of its expiry month, UTC.
    def self.expired_by?(exp_month, exp_year, time)
      time.utc >= Time.utc(exp_year, exp_month).next_month
    end

    def initialize(now, dry_run)
      @now = now
      @horizon = now + Tang.card_expiring_lead_time
      @dry_run = dry_run
      @report = Report.new(dry_run: dry_run, considered: 0, card_fine: 0, skipped: 0, emailed_ids: [], failures: {})
    end

    def call
      return @report unless Tang.customer_card_expiring_enabled

      Subscription.where(status: RENEWING, cancel_at: nil, pause_behavior: nil)
                  .includes(:customer).find_each { |subscription| check(subscription) }
      @report
    end

    private

    def check(subscription)
      card = considered_card(subscription)
      return if card.nil?

      @report.considered += 1
      stripe_subscription = Stripe::Subscription.retrieve(id: subscription.stripe_id, expand: EXPAND)
      decide(subscription, card, stripe_subscription)
    rescue StandardError => e
      @report.failures[subscription.customer_id] = e.class.name
    end

    # The customer's card when local records say it may need an email, so no
    # Stripe request is made for the rest.
    def considered_card(subscription)
      customer = subscription.customer
      return unless customer&.customer_card_expiring_emails_enabled && customer.email.present?
      return unless customer.subscriptions.order(:created_at, :id).last == subscription

      card = customer.card
      return if card.nil? || card.exp_month.blank? || card.exp_year.blank?

      card if self.class.expired_by?(card.exp_month, card.exp_year, @horizon) &&
              !recorded?(card, card.stripe_id, card.exp_month, card.exp_year)
    end

    def decide(subscription, card, stripe_subscription)
      stripe_card = charged_card(stripe_subscription)
      return @report.skipped += 1 if stripe_card.nil?

      saved = stripe_card[:id].present? && stripe_card[:id] == card.stripe_id
      refresh(card, stripe_card) if saved && !@dry_run
      return @report.skipped += 1 unless renewing?(stripe_subscription)

      month = stripe_card[:exp_month]
      year = stripe_card[:exp_year]
      next_charge_at = Time.zone.at(stripe_subscription[:current_period_end])
      return @report.card_fine += 1 unless self.class.expired_by?(month, year, next_charge_at)
      return @report.skipped += 1 if next_charge_at > @horizon || recorded?(card, stripe_card[:id], month, year)
      return @report.skipped += 1 unless @dry_run || first_to_record?(card, stripe_card[:id], month, year)

      deliver(subscription, next_charge_at, checked(stripe_card, saved)) unless @dry_run
      @report.emailed_ids << subscription.customer_id
    end

    def renewing?(stripe_subscription)
      RENEWING.include?(stripe_subscription[:status]) &&
        !stripe_subscription[:cancel_at_period_end] &&
        stripe_subscription[:cancel_at].nil? &&
        stripe_subscription[:pause_collection].nil?
    end

    # The card Stripe will charge, in Stripe's order, with the id of what is
    # charged, or nil when that is not a card.
    def charged_card(stripe_subscription)
      customer = expanded(stripe_subscription[:customer])
      invoice_settings = customer && customer[:invoice_settings]
      method = expanded(stripe_subscription[:default_payment_method]) ||
               expanded(stripe_subscription[:default_source]) ||
               expanded(invoice_settings && invoice_settings[:default_payment_method]) ||
               expanded(customer && customer[:default_source])
      return nil if method.nil?

      card = method if method[:object] == 'card'
      card = method[:card] if method[:object] == 'payment_method' && method[:type] == 'card'
      return nil if card.nil?

      { id: method[:id], exp_month: card[:exp_month], exp_year: card[:exp_year],
        last4: card[:last4], brand: card[:brand] }
    end

    def expanded(value)
      raise UnexpandedObject, 'Stripe returned an id for an expanded field' if value.is_a?(String)

      value
    end

    # Brings the saved card up to date, so a card Stripe renewed stops being
    # considered. Only for the card Stripe charges: another card's details
    # would leave the row naming one card and describing another.
    def refresh(card, stripe_card)
      card.assign_attributes(exp_month: stripe_card[:exp_month], exp_year: stripe_card[:exp_year],
                             last4: stripe_card[:last4], brand: stripe_card[:brand])
      card.save(validate: false) if card.changed?
    end

    # The record is the charged card's Stripe id and expiry, kept on the saved
    # card's row whichever card is charged, so the same card's expiry is never
    # emailed twice and a replacement with the same expiry is judged on its
    # own. A record with no id was written before the id was kept, or by a
    # host without the column, and counts for any card with that expiry.
    def recorded?(card, stripe_id, month, year)
      card.expiring_email_exp_month == month && card.expiring_email_exp_year == year &&
        (!keyed? || card.expiring_email_card_stripe_id.nil? || card.expiring_email_card_stripe_id == stripe_id)
    end

    # Succeeds for one run only, so two runs at once send one email.
    def first_to_record?(card, stripe_id, month, year)
      condition = 'expiring_email_exp_month IS NULL OR expiring_email_exp_year IS NULL OR ' \
                  'expiring_email_exp_month <> :month OR expiring_email_exp_year <> :year'
      record = { expiring_email_exp_month: month, expiring_email_exp_year: year, expiring_email_sent_at: @now }
      if keyed?
        condition += ' OR (expiring_email_card_stripe_id IS NOT NULL AND expiring_email_card_stripe_id <> :id)'
        record[:expiring_email_card_stripe_id] = stripe_id
      end
      Card.where(id: card.id).where(condition, month: month, year: year, id: stripe_id).update_all(record) == 1
    end

    # Whether the host has the column that names the card. Without it, the
    # record is the expiry alone, as before.
    def keyed?
      @keyed = Card.column_names.include?('expiring_email_card_stripe_id') if @keyed.nil?
      @keyed
    end

    # What the email shows, as checked here. When it is the saved card, the
    # mailer sends nothing if that card has changed by the time it runs.
    def checked(stripe_card, saved)
      { 'stripe_id' => stripe_card[:id], 'brand' => stripe_card[:brand], 'last4' => stripe_card[:last4],
        'exp_month' => stripe_card[:exp_month], 'exp_year' => stripe_card[:exp_year], 'saved' => saved }
    end

    def deliver(subscription, next_charge_at, checked)
      mail = StripeMailer.customer_card_expiring(subscription, next_charge_at, checked)
      Tang.delayed_email ? mail.deliver_later : mail.deliver_now
    end
  end
end
