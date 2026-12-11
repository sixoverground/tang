class AddPaymentFailedEmailsToInvoices < ActiveRecord::Migration[6.1]
  def change
    add_column :tang_invoices, :customer_payment_failed_email_sent_at, :datetime
    add_column :tang_invoices, :admin_payment_failed_email_sent_at, :datetime
  end
end
