require 'rails_helper'

# Stripe sends invoice.payment_failed once per failed attempt. Each of the two
# payment failed emails goes out once per invoice, recorded on the invoice row.
describe 'Payment failed emails', type: :request do
  include ActiveJob::TestHelper

  let(:stripe_helper) { StripeMock.create_test_helper }
  let(:subscription) { create_stripe_backed_subscription(stripe_helper) }
  let(:customer) { subscription.customer }
  let(:invoice) { FactoryBot.create(:invoice, customer: customer, subscription: subscription) }
  let(:delivery_failed) { Class.new(StandardError) }

  before do
    StripeMock.start
    ActionMailer::Base.deliveries.clear
  end

  after do
    Tang.delayed_email = false
    Tang.admin_payment_failed_enabled = true
    StripeMock.stop
  end

  def stripe_charge
    Stripe::Charge.create(amount: 1000, currency: 'usd', source: stripe_helper.generate_card_token)
  end

  def failed_event(invoice, attempt_count: 1, charge: stripe_charge.id)
    StripeMock.mock_webhook_event(
      'invoice.payment_failed',
      id: invoice.stripe_id, subscription: invoice.subscription.stripe_id,
      charge: charge, attempt_count: attempt_count
    )
  end

  def deliver(event)
    allow(Stripe::Webhook).to receive(:construct_event).and_return(event)
    post '/stripe_event', params: { id: event.id }
    expect(response.code).to eq('200')
  end

  # The payment failed emails delivered so far: [customer, admin].
  def sent
    count = ->(to, subject) { ActionMailer::Base.deliveries.count { |mail| mail.to == [to] && mail.subject == subject } }
    [count.call(customer.email, 'Oops! Your payment could not be processed.'),
     count.call(Tang.admin_email, 'Oh no! Charge failed!')]
  end

  def recorded(invoice)
    invoice.reload
    [invoice.customer_payment_failed_email_sent_at, invoice.admin_payment_failed_email_sent_at]
  end

  it 'sends each email once for two failed attempts on one invoice, and still records each attempt' do
    first = failed_event(invoice, attempt_count: 1)
    second = failed_event(invoice, attempt_count: 2)
    requests = record_stripe_requests

    deliver(first)
    deliver(second)

    expect(sent).to eq([1, 1])
    expect(recorded(invoice)).to all(be_present)
    expect(invoice.charges.count).to eq(2)
    expect(subscription.reload).to be_past_due
    expect(requests).to eq([
                             [:get, "/v1/events/#{first.id}", {}],
                             [:get, "/v1/charges/#{first.data.object.charge}", {}],
                             [:get, "/v1/events/#{second.id}", {}],
                             [:get, "/v1/charges/#{second.data.object.charge}", {}]
                           ])
  end

  it 'sends each email once when a later attempt arrives before an earlier one' do
    later = failed_event(invoice, attempt_count: 3)
    earlier = failed_event(invoice, attempt_count: 2)

    deliver(later)
    deliver(earlier)

    expect(sent).to eq([1, 1])
    expect(invoice.charges.count).to eq(2)
  end

  it 'sends nothing more for an attempt made by hand, with the same attempt count' do
    deliver(failed_event(invoice, attempt_count: 1))
    deliver(failed_event(invoice, attempt_count: 1))

    expect(sent).to eq([1, 1])
    expect(invoice.charges.count).to eq(2)
  end

  it 'sends nothing the second time the same event is posted' do
    event = failed_event(invoice)

    deliver(event)
    deliver(event)

    expect(sent).to eq([1, 1])
    expect(Tang::StripeWebhook.where(stripe_id: event.id).count).to eq(1)
  end

  it 'sends each email once for each invoice of the same customer' do
    other_invoice = FactoryBot.create(:invoice, customer: customer, subscription: subscription)

    deliver(failed_event(invoice))
    deliver(failed_event(other_invoice))
    deliver(failed_event(other_invoice, attempt_count: 2))

    expect(sent).to eq([2, 2])
    expect(recorded(invoice)).to all(be_present)
    expect(recorded(other_invoice)).to all(be_present)
  end

  it 'sends nothing more for an invoice that failed, was paid and then failed again' do
    deliver(failed_event(invoice))
    deliver(StripeMock.mock_webhook_event('invoice.payment_succeeded',
                                          id: invoice.stripe_id, subscription: subscription.stripe_id,
                                          charge: stripe_charge.id))
    deliver(failed_event(invoice, attempt_count: 2))

    expect(sent).to eq([1, 1])
  end

  it 'records no customer email while the customer has it off, and sends it once when they turn it on' do
    customer.update!(customer_payment_failed_emails_enabled: false)

    deliver(failed_event(invoice))
    expect(sent).to eq([0, 1])
    expect(recorded(invoice).first).to be_nil

    customer.update!(customer_payment_failed_emails_enabled: true)
    deliver(failed_event(invoice, attempt_count: 2))
    deliver(failed_event(invoice, attempt_count: 3))

    expect(sent).to eq([1, 1])
  end

  it 'sends the customer email once and records no admin email with the admin email off' do
    Tang.admin_payment_failed_enabled = false

    deliver(failed_event(invoice))
    deliver(failed_event(invoice, attempt_count: 2))

    expect(sent).to eq([1, 0])
    expect(recorded(invoice).last).to be_nil
  end

  it 'sends and records nothing for an attempt with no charge, then sends for one with a charge' do
    deliver(failed_event(invoice, charge: nil))

    expect(sent).to eq([0, 0])
    expect(recorded(invoice)).to eq([nil, nil])
    expect(invoice.charges.count).to eq(0)

    deliver(failed_event(invoice, attempt_count: 2))
    deliver(failed_event(invoice, attempt_count: 3))

    expect(sent).to eq([1, 1])
  end

  it 'sends nothing when another handler records the emails first' do
    allow(Tang::FailInvoice).to receive(:call).and_wrap_original do |original, stripe_invoice|
      original.call(stripe_invoice).tap do
        Tang::Invoice.where(id: invoice.id).update_all(customer_payment_failed_email_sent_at: 1.minute.ago,
                                                       admin_payment_failed_email_sent_at: 1.minute.ago)
      end
    end

    deliver(failed_event(invoice))

    expect(sent).to eq([0, 0])
    expect(invoice.charges.count).to eq(1)
  end

  it 'clears the record and raises when delivery fails, so the next attempt sends' do
    failing = true
    allow(Tang::StripeMailer).to receive(:customer_payment_failed).and_wrap_original do |original, *args|
      original.call(*args).tap { |mail| allow(mail).to receive(:deliver_now).and_raise(delivery_failed) if failing }
    end

    show_exceptions = Rails.application.env_config['action_dispatch.show_exceptions']
    Rails.application.env_config['action_dispatch.show_exceptions'] = :none
    begin
      expect { deliver(failed_event(invoice)) }.to raise_error(delivery_failed)
    ensure
      Rails.application.env_config['action_dispatch.show_exceptions'] = show_exceptions
    end
    expect(recorded(invoice).first).to be_nil
    expect(sent).to eq([0, 0])

    failing = false
    deliver(failed_event(invoice, attempt_count: 2))
    deliver(failed_event(invoice, attempt_count: 3))

    expect(sent).to eq([1, 1])
  end

  context 'when the host has not added the columns' do
    columns = %w[customer_payment_failed_email_sent_at admin_payment_failed_email_sent_at]

    around do |example|
      ignored = Tang::Invoice.ignored_columns
      Tang::Invoice.ignored_columns = ignored + columns
      Tang::Invoice.reset_column_information
      example.run
    ensure
      Tang::Invoice.ignored_columns = ignored
      Tang::Invoice.reset_column_information
    end

    it 'sends both emails on every failed attempt, as before' do
      expect(Tang::Invoice.column_names & columns).to be_empty

      deliver(failed_event(invoice))
      deliver(failed_event(invoice, attempt_count: 2))

      expect(sent).to eq([2, 2])
      expect(invoice.charges.count).to eq(2)
    end
  end

  it 'enqueues each email once with delayed email on' do
    Tang.delayed_email = true

    expect do
      deliver(failed_event(invoice))
      deliver(failed_event(invoice, attempt_count: 2))
    end.to have_enqueued_mail(Tang::StripeMailer, :customer_payment_failed).once.and(
      have_enqueued_mail(Tang::StripeMailer, :admin_payment_failed).once
    )
    expect(sent).to eq([0, 0])
  end

  # Stripe can still attempt an invoice after its subscription has ended, and
  # can deliver that attempt after the cancel.
  %w[canceled unpaid].each do |status|
    it "records an attempt on a #{status} subscription, keeps it #{status} and sends nothing" do
      subscription.update_column(:status, status)
      event = failed_event(invoice)
      requests = record_stripe_requests

      expect { deliver(event) }.not_to(change { ActionMailer::Base.deliveries.count })
      expect(invoice.charges.count).to eq(1)
      expect(subscription.reload.status).to eq(status)
      expect(recorded(invoice)).to eq([nil, nil])
      expect(requests).to eq([[:get, "/v1/events/#{event.id}", {}],
                              [:get, "/v1/charges/#{event.data.object.charge}", {}]])
    end
  end

  it 'sends nothing more for an attempt on an invoice whose subscription was canceled after it first failed' do
    deliver(failed_event(invoice))
    expect(sent).to eq([1, 1])
    expect(subscription.reload).to be_past_due

    subscription.mark_canceled!
    deliver(failed_event(invoice, attempt_count: 2))

    expect(sent).to eq([1, 1])
    expect(invoice.charges.count).to eq(2)
    expect(subscription.reload).to be_canceled
  end

  it 'sends nothing for a canceled subscription when the invoice row holds no subscription' do
    subscription.update_column(:status, 'canceled')
    event = failed_event(invoice)
    invoice.update_column(:subscription_id, nil)

    deliver(event)

    expect(sent).to eq([0, 0])
    expect(invoice.charges.count).to eq(1)
  end

  it 'sends each email once for a subscription that is already past due' do
    subscription.update_column(:status, 'past_due')

    deliver(failed_event(invoice))
    deliver(failed_event(invoice, attempt_count: 2))

    expect(sent).to eq([1, 1])
    expect(subscription.reload).to be_past_due
  end

  it 'reads a subscription the host does not have from Stripe, as before' do
    stripe_id = subscription.stripe_id
    customer.update!(stripe_id: Stripe::Subscription.retrieve(stripe_id).customer)
    event = failed_event(invoice)
    invoice.update_column(:subscription_id, nil)
    subscription.destroy!
    # Fields Stripe sends on a subscription and stripe-ruby-mock leaves out.
    unmocked = { application_fee_percent: nil, cancel_at: nil, canceled_at: nil }
    record_stripe_requests { |_method, path, _params, data| path.include?(stripe_id) ? unmocked.merge(data) : data }

    deliver(event)

    expect(sent).to eq([1, 1])
    expect(invoice.reload.subscription.stripe_id).to eq(stripe_id)
    expect(invoice.subscription).to be_past_due
  end
end
