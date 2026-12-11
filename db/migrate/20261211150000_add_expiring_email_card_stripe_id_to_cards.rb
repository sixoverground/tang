class AddExpiringEmailCardStripeIdToCards < ActiveRecord::Migration[6.1]
  def change
    add_column :tang_cards, :expiring_email_card_stripe_id, :string
  end
end
