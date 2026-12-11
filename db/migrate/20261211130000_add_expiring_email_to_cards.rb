class AddExpiringEmailToCards < ActiveRecord::Migration[6.1]
  def change
    add_column :tang_cards, :expiring_email_exp_month, :integer
    add_column :tang_cards, :expiring_email_exp_year, :integer
    add_column :tang_cards, :expiring_email_sent_at, :datetime
  end
end
