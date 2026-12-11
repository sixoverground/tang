module Tang
  class Card < ActiveRecord::Base
    belongs_to :customer, class_name: Tang.customer_class.to_s

    validates :customer, presence: true, uniqueness: true
    validates :stripe_id, presence: true, uniqueness: true
    validates :name, presence: true
    validates :last4, numericality: { only_integer: true, greater_than_or_equal_to: 0 },
                      length: { is: 4 }
    validates :exp_month, numericality: { only_integer: true, greater_than_or_equal_to: 1, less_than_or_equal_to: 12 }
    validates :exp_year, numericality: {
      only_integer: true,
      greater_than_or_equal_to: Date.today.year - 30.years,
      less_than_or_equal_to: Date.today.year + 70.years
    }
    validates :address_zip, presence: true

    before_destroy :delete_stripe_card

    def update_from_stripe(stripe_card)
      self.stripe_id = stripe_card.id
      self.address_city = stripe_card.address_city
      self.address_country = stripe_card.address_country
      self.address_line1 = stripe_card.address_line1
      self.address_line1_check = stripe_card.address_line1_check
      self.address_line2 = stripe_card.address_line2
      self.address_state = stripe_card.address_state
      self.address_zip = stripe_card.address_zip
      self.address_zip_check = stripe_card.address_zip_check
      self.brand = stripe_card.brand
      self.country = stripe_card.country
      self.cvc_check = stripe_card.cvc_check
      self.exp_month = stripe_card.exp_month
      self.exp_year = stripe_card.exp_year
      self.fingerprint = stripe_card.fingerprint
      self.funding = stripe_card.funding
      self.last4 = stripe_card.last4
      self.name = stripe_card.name
      save(validate: false)
    end

    CARD_FIELDS = %w[exp_month exp_year last4 brand fingerprint funding country cvc_check].freeze
    SOURCE_FIELDS = %w[name address_city address_country address_line1 address_line1_check address_line2
                       address_state address_zip address_zip_check].freeze

    # Brings the row up to date from a card object or a card payment method,
    # as Stripe returned it. A payment method carries no name or address, so
    # those are kept; its CVC check is read from `card.checks`. A row pointed
    # at another card takes that card's CVC check, null when Stripe has none.
    # Anything else, or a deleted object, changes nothing.
    # The expiring email record is never touched. A row that no longer holds
    # the Stripe id it was loaded with, because the card was replaced while
    # Stripe was read, is left as the replacement wrote it.
    def sync_from_stripe(stripe_object)
      return false if stripe_object[:deleted]

      details, fields = sync_details(stripe_object)
      return false if details.nil?

      details = details.to_hash
      assign_details(stripe_object[:id], details, fields)
      changed? && write_unless_replaced
    end

    # Syncs the row with this Stripe id from what the block reads from
    # Stripe, when the row exists. A card Stripe no longer has changes nothing.
    def self.sync_from_stripe(stripe_id)
      card = find_by(stripe_id: stripe_id)
      card&.sync_from_stripe(yield)
    rescue Stripe::InvalidRequestError => e
      raise unless e.http_status == 404
    end

    def self.from_stripe(stripe_card, customer)
      card = Card.find_or_initialize_by(stripe_id: stripe_card.id) do |c|
        c.customer = customer
        c.address_city = stripe_card.address_city
        c.address_country = stripe_card.address_country
        c.address_line1 = stripe_card.address_line1
        c.address_line1_check = stripe_card.address_line1_check
        c.address_line2 = stripe_card.address_line2
        c.address_state = stripe_card.address_state
        c.address_zip = stripe_card.address_zip
        c.address_zip_check = stripe_card.address_zip_check
        c.brand = stripe_card.brand
        c.country = stripe_card.country
        c.cvc_check = stripe_card.cvc_check
        c.exp_month = stripe_card.exp_month
        c.exp_year = stripe_card.exp_year
        c.funding = stripe_card.funding
        c.last4 = stripe_card.last4
        c.name = stripe_card.name
      end
      card.save(validate: false) if card.new_record?
      card
    end

    private

    def sync_details(stripe_object)
      if stripe_object[:object] == 'card'
        [stripe_object, CARD_FIELDS + SOURCE_FIELDS]
      elsif stripe_object[:object] == 'payment_method' && stripe_object[:type] == 'card' && stripe_object[:card]
        card = stripe_object[:card].to_hash
        checks = card[:checks]
        [checks.is_a?(Hash) ? card.merge(cvc_check: checks[:cvc_check]) : card, CARD_FIELDS]
      end
    end

    def assign_details(stripe_id, details, fields)
      self.stripe_id = stripe_id
      fields.each { |field| self[field] = details[field.to_sym] if details.key?(field.to_sym) }
      self.cvc_check = details[:cvc_check] if stripe_id_changed?
    end

    # One conditional write, so a replacement saved after this row was loaded
    # is never overwritten with the old card's details.
    def write_unless_replaced
      self.updated_at = Time.current if has_attribute?(:updated_at)
      changes = changes_to_save.transform_values(&:last)
      written = self.class.where(id: id, stripe_id: stripe_id_in_database).update_all(changes) == 1
      written ? changes_applied : restore_attributes
      written
    end

    def delete_stripe_card
      DeleteCard.call(self)
    end
  end
end
