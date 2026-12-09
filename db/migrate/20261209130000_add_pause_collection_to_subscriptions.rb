class AddPauseCollectionToSubscriptions < ActiveRecord::Migration[6.1]
  def change
    add_column :tang_subscriptions, :pause_behavior, :string
    add_column :tang_subscriptions, :pause_resumes_at, :datetime
  end
end
