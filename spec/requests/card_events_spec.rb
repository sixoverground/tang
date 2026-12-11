require 'rails_helper'

# Stripe can change a saved card without the host, for example when its card
# updater renews one. These events bring the saved card up to date from
# Stripe as it is now.
describe 'Card events', type: :request do
  include ActiveJob::TestHelper

  before { StripeMock.start }
  after { StripeMock.stop }

  let(:stripe_helper) { StripeMock.create_test_helper }
  let(:stripe_customer) do
    Stripe::Customer.create(source: stripe_helper.generate_card_token(last4: '4242', exp_month: 1, exp_year: 2027))
  end
  let(:customer) { FactoryBot.create(:customer, stripe_id: stripe_customer.id) }
  let!(:card) do
    FactoryBot.create(:card, customer: customer, stripe_id: stripe_customer.default_source,
                             brand: 'Visa', last4: '4242', exp_month: 1, exp_year: 2027)
  end
  let(:renewed) { { exp_month: 1, exp_year: 2030, last4: '1881', brand: 'Discover' } }

  # Posts the event. Every read other than the event's answers with the
  # fields in now, standing in for the object as Stripe has it now.
  def deliver(event, now: {})
    allow(Stripe::Webhook).to receive(:construct_event).and_return(event)
    requests = record_stripe_requests do |method, path, _params, data|
      method == :get && !path.start_with?('/v1/events/') ? data.deep_merge(now) : data
    end
    post '/stripe_event', params: { id: event.id }
    expect(response.code).to eq('200')
    requests
  end

  def source_updated(fields = {})
    StripeMock.mock_webhook_event('customer.source.updated', id: card.stripe_id, customer: stripe_customer.id,
                                                             exp_month: 2, exp_year: 2028, last4: '4242', **fields)
  end

  # stripe-ruby-mock has no fixture for this event.
  def automatically_updated(payment_method)
    Stripe::Event.construct_from(StripeMock.instance.generate_webhook_event(
                                   object: 'event', type: 'payment_method.automatically_updated',
                                   created: Time.now.to_i, data: { object: payment_method }
                                 ))
  end

  def card_payment_method
    Stripe::PaymentMethod.create(type: 'card', card: { number: '4242424242424242', exp_month: 1, exp_year: 2027 })
  end

  def details(card)
    card.reload.slice(:stripe_id, :exp_month, :exp_year, :last4, :brand).values
  end

  def event_read(event)
    [:get, "/v1/events/#{event.id}", {}]
  end

  describe 'customer.source.updated' do
    it "writes the card as Stripe has it now, not the event's values, with one GET" do
      event = source_updated

      requests = deliver(event, now: renewed)

      expect(details(card)).to eq([card.stripe_id, 1, 2030, '1881', 'Discover'])
      expect(requests).to eq([event_read(event),
                              [:get, "/v1/customers/#{stripe_customer.id}/sources/#{card.stripe_id}", {}]])
    end

    it 'leaves a run nothing to ask Stripe about once the card is renewed' do
      FactoryBot.create(:subscription, customer: customer)
      deliver(source_updated, now: renewed)
      requests = record_stripe_requests

      report = Tang::NotifyExpiringCards.call(now: Time.utc(2027, 1, 20))

      expect(report.considered).to eq(0)
      expect(requests).to be_empty
    end

    {
      'a card no row holds' => { id: 'card_unknown' },
      'a bank account' => { object: 'bank_account' },
      'a customer the host does not know' => { id: 'card_elsewhere', customer: 'cus_unknown' }
    }.each do |object, fields|
      it "changes nothing and reads nothing for #{object}" do
        event = source_updated(fields)
        before = card.reload.attributes

        requests = deliver(event, now: renewed)

        expect(card.reload.attributes).to eq(before)
        expect(requests).to eq([event_read(event)])
      end
    end

    it 'changes nothing for a source Stripe no longer has' do
      Stripe::Customer.delete_source(stripe_customer.id, card.stripe_id)
      before = card.reload.attributes

      deliver(source_updated)

      expect(card.reload.attributes).to eq(before)
    end

    it 'handles an event id delivered twice once' do
      event = source_updated
      deliver(event, now: renewed)

      requests = deliver(event, now: { exp_year: 2031 })

      expect(card.reload.exp_year).to eq(2030)
      expect(requests).to be_empty
    end
  end

  describe 'payment_method.automatically_updated' do
    let(:payment_method) { card_payment_method }
    let(:stripe_now) { { card: { exp_month: 4, exp_year: 2031, last4: '5555', brand: 'mastercard' } } }

    before { card.update_columns(stripe_id: payment_method.id) }

    it "writes the card as Stripe has it now, not the event's values, with one GET" do
      event = automatically_updated(payment_method.to_hash.deep_merge(card: { exp_month: 2, exp_year: 2028 }))

      requests = deliver(event, now: stripe_now)

      expect(details(card)).to eq([payment_method.id, 4, 2031, '5555', 'mastercard'])
      expect(requests).to eq([event_read(event), [:get, "/v1/payment_methods/#{payment_method.id}", {}]])
    end

    {
      'an id no row holds' => { id: 'pm_unknown' },
      'a payment method that is not a card' => { type: 'sepa_debit' }
    }.each do |object, fields|
      it "changes nothing and reads nothing for #{object}" do
        event = automatically_updated(payment_method.to_hash.merge(fields))
        before = card.reload.attributes

        requests = deliver(event, now: stripe_now)

        expect(card.reload.attributes).to eq(before)
        expect(requests).to eq([event_read(event)])
      end
    end
  end

  it 'sends no email, writes nothing to Stripe, keeps one row, and leaves the record as it was' do
    record = { expiring_email_exp_month: 1, expiring_email_exp_year: 2027,
               expiring_email_sent_at: Time.utc(2027, 1, 10), expiring_email_card_stripe_id: card.stripe_id }
    card.update_columns(record)
    payment_method = card_payment_method
    other = FactoryBot.create(:card, stripe_id: payment_method.id, expiring_email_exp_month: 1,
                                     expiring_email_exp_year: 2027)
    requests = []

    expect do
      requests += deliver(source_updated, now: renewed)
      requests += deliver(automatically_updated(payment_method.to_hash), now: { card: { exp_year: 2031 } })
    end.not_to(change { [Tang::Card.count, ActionMailer::Base.deliveries.count] })

    expect(enqueued_jobs).to be_empty
    expect(requests.map(&:first).uniq).to eq([:get])
    expect(card.reload.slice(*record.keys).symbolize_keys).to eq(record)
    expect(other.reload.slice(:exp_year, :expiring_email_exp_month, :expiring_email_exp_year).values)
      .to eq([2031, 1, 2027])
  end
end
