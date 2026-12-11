class AddCustomerCardExpiringEmailsEnabled < ActiveRecord::Migration[6.1]
  def change
    add_column Tang.customer_class.to_s.downcase.pluralize, :customer_card_expiring_emails_enabled,
               :boolean, null: false, default: true
  end
end
