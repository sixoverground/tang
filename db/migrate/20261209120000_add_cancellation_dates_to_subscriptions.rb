class AddCancellationDatesToSubscriptions < ActiveRecord::Migration[6.1]
  def change
    add_column :tang_subscriptions, :cancel_at, :datetime
    add_column :tang_subscriptions, :canceled_at, :datetime
  end
end
