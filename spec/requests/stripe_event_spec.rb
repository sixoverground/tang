require 'rails_helper'

describe 'Stripe Events', type: :request do
  let(:stripe_helper) { StripeMock.create_test_helper }
  before { StripeMock.start }
  after { StripeMock.stop }

  def bypass_event_signature(payload)
    event = Stripe::Event.construct_from(JSON.parse(payload, symbolize_names: true))
    expect(Stripe::Webhook).to receive(:construct_event).and_return(event)
  end

  describe 'charge.dispute.created' do
    it 'mocks a stripe webhook' do
      charge = FactoryBot.create(:charge)

      event = StripeMock.mock_webhook_event('charge.dispute.created', charge: charge.stripe_id)
      dispute_object = event.data.object
      bypass_event_signature(event.to_json)

      deliveries = Tang::StripeMailer.deliveries.length

      post '/stripe_event', params: { id: event.id }
      expect(response.code).to eq('200')

      expect(Tang::StripeMailer.deliveries.length).to eq(deliveries + 1)

      expect(dispute_object.id).to_not be_nil
      expect(dispute_object.charge).to_not be_nil
    end
  end

  describe 'charge.dispute.updated' do
    it 'mocks a stripe webhook' do
      event = StripeMock.mock_webhook_event('charge.dispute.updated')
      dispute_object = event.data.object
      bypass_event_signature(event.to_json)

      post '/stripe_event', params: { id: event.id }
      expect(response.code).to eq('200')

      expect(dispute_object.id).to_not be_nil
      expect(dispute_object.charge).to_not be_nil
    end
  end

  describe 'charge.dispute.closed' do
    it 'mocks a stripe webhook' do
      event = StripeMock.mock_webhook_event('charge.dispute.closed')
      dispute_object = event.data.object
      bypass_event_signature(event.to_json)

      post '/stripe_event', params: { id: event.id }
      expect(response.code).to eq('200')

      expect(dispute_object.id).to_not be_nil
      expect(dispute_object.charge).to_not be_nil
    end
  end

  describe 'invoice.created' do
    it 'mocks a stripe webhook' do
      event = StripeMock.mock_webhook_event('invoice.created')
      invoice_object = event.data.object
      bypass_event_signature(event.to_json)

      post '/stripe_event', params: { id: event.id }
      expect(response.code).to eq('200')

      expect(invoice_object.id).to_not be_nil
    end
  end

  describe 'invoice.payment_succeeded' do
    it 'mocks a stripe webhook' do
      stripe_product = stripe_helper.create_product
      stripe_plan = stripe_helper.create_plan(product: stripe_product.id)
      customer = FactoryBot.create(:customer)
      stripe_customer = Stripe::Customer.create(
        source: stripe_helper.generate_card_token,
        plan: stripe_plan.id,
        email: customer.email
      )
      subscription = FactoryBot.create(:subscription, stripe_id: stripe_customer.subscriptions.first.id)
      stripe_charge = Stripe::Charge.create(
        amount: stripe_plan.amount,
        currency: stripe_plan.currency,
        customer: stripe_customer.id
      )
      invoice = FactoryBot.create(:invoice, subscription: subscription)

      event = StripeMock.mock_webhook_event(
        'invoice.payment_succeeded',
        subscription: subscription.stripe_id,
        charge: stripe_charge.id,
        id: invoice.stripe_id
      )
      invoice_object = event.data.object
      bypass_event_signature(event.to_json)

      deliveries = Tang::StripeMailer.deliveries.length

      post '/stripe_event', params: { id: event.id }
      expect(response.code).to eq('200')

      expect(Tang::StripeMailer.deliveries.length).to eq(deliveries + 2)

      expect(invoice_object.id).to_not be_nil
      expect(invoice_object.charge).to_not be_nil
      expect(invoice_object.subscription).to_not be_nil
    end
  end

  describe 'invoice.payment_failed' do
    it 'mocks a stripe webhook' do
      stripe_product = stripe_helper.create_product
      stripe_plan = stripe_helper.create_plan(product: stripe_product.id)
      customer = FactoryBot.create(:customer)
      stripe_customer = Stripe::Customer.create(
        source: stripe_helper.generate_card_token,
        plan: stripe_plan.id,
        email: customer.email
      )
      subscription = FactoryBot.create(:subscription, stripe_id: stripe_customer.subscriptions.first.id)
      stripe_charge = Stripe::Charge.create(
        amount: stripe_plan.amount,
        currency: stripe_plan.currency,
        customer: stripe_customer.id
      )
      invoice = FactoryBot.create(:invoice, subscription: subscription)

      event = StripeMock.mock_webhook_event(
        'invoice.payment_failed',
        subscription: subscription.stripe_id,
        charge: stripe_charge.id,
        id: invoice.stripe_id
      )
      invoice_object = event.data.object
      bypass_event_signature(event.to_json)

      deliveries = Tang::StripeMailer.deliveries.length

      post '/stripe_event', params: { id: event.id }
      expect(response.code).to eq('200')

      expect(Tang::StripeMailer.deliveries.length).to eq(deliveries + 2)

      expect(invoice_object.id).to_not be_nil
      expect(invoice_object.charge).to_not be_nil
      expect(invoice_object.subscription).to_not be_nil
    end
  end

  describe 'customer.subscription.updated' do
    let(:cancel_at) { 1.month.from_now.change(usec: 0) }
    let(:canceled_at) { Time.zone.now.change(usec: 0) }

    def deliver(event)
      bypass_event_signature(event.to_json)
      requests = record_stripe_requests
      post '/stripe_event', params: { id: event.id }
      requests
    end

    it 'stores cancel_at and canceled_at and makes no Stripe request' do
      subscription = FactoryBot.create(:subscription)
      event = StripeMock.mock_webhook_event(
        'customer.subscription.updated',
        id: subscription.stripe_id, cancel_at_period_end: true,
        cancel_at: cancel_at.to_i, canceled_at: canceled_at.to_i
      )

      requests = deliver(event)
      expect(response.code).to eq('200')

      subscription.reload
      expect(subscription.cancel_at).to eq(cancel_at)
      expect(subscription.canceled_at).to eq(canceled_at)
      expect(subscription.status).to eq('active')
      expect(requests).to eq([[:get, "/v1/events/#{event.id}", {}]])
    end

    it 'clears the dates when the event has none and makes no Stripe request' do
      subscription = FactoryBot.create(:subscription, cancel_at: cancel_at, canceled_at: canceled_at)
      event = StripeMock.mock_webhook_event(
        'customer.subscription.updated',
        id: subscription.stripe_id, cancel_at_period_end: false, cancel_at: nil, canceled_at: nil
      )

      requests = deliver(event)
      expect(response.code).to eq('200')

      subscription.reload
      expect(subscription.cancel_at).to be_nil
      expect(subscription.canceled_at).to be_nil
      expect(requests).to eq([[:get, "/v1/events/#{event.id}", {}]])
    end

    it 'changes nothing else on the row' do
      subscription = FactoryBot.create(:subscription, status: 'past_due', quantity: 2)
      event = StripeMock.mock_webhook_event(
        'customer.subscription.updated',
        id: subscription.stripe_id, status: 'active', quantity: 5, cancel_at: cancel_at.to_i
      )

      deliver(event)

      subscription.reload
      expect(subscription.status).to eq('past_due')
      expect(subscription.quantity).to eq(2)
      expect(subscription.cancel_at).to eq(cancel_at)
    end

    it 'answers 200 and changes nothing for a subscription the host does not have' do
      subscription = FactoryBot.create(:subscription)
      event = StripeMock.mock_webhook_event(
        'customer.subscription.updated', id: 'sub_unknown', cancel_at: cancel_at.to_i
      )

      expect { deliver(event) }.not_to(change { Tang::Subscription.count })
      expect(response.code).to eq('200')
      expect(subscription.reload.cancel_at).to be_nil
    end
  end

  describe 'customer.subscription.deleted' do
    it 'mocks a stripe webhook' do
      subscription = FactoryBot.create(:subscription)

      event = StripeMock.mock_webhook_event('customer.subscription.deleted', id: subscription.stripe_id)
      subscription_object = event.data.object
      bypass_event_signature(event.to_json)

      post '/stripe_event', params: { id: event.id }
      expect(response.code).to eq('200')

      expect(subscription_object.id).to_not be_nil
    end

    it 'closes the local record without calling Stripe' do
      subscription = FactoryBot.create(:subscription, status: 'past_due')
      canceled_at = Time.zone.now.change(usec: 0)
      event = StripeMock.mock_webhook_event(
        'customer.subscription.deleted', id: subscription.stripe_id, canceled_at: canceled_at.to_i
      )
      bypass_event_signature(event.to_json)
      requests = record_stripe_requests

      post '/stripe_event', params: { id: event.id }
      expect(response.code).to eq('200')

      subscription.reload
      expect(subscription).to be_canceled
      expect(subscription.canceled_at).to eq(canceled_at)
      expect(requests).to eq([[:get, "/v1/events/#{event.id}", {}]])
    end

    it 'closes an unpaid record' do
      subscription = FactoryBot.create(:subscription, status: 'unpaid')
      event = StripeMock.mock_webhook_event('customer.subscription.deleted', id: subscription.stripe_id)
      bypass_event_signature(event.to_json)

      post '/stripe_event', params: { id: event.id }
      expect(response.code).to eq('200')
      expect(subscription.reload).to be_canceled
    end

    it 'answers 200 and changes nothing for a subscription the host does not have' do
      subscription = FactoryBot.create(:subscription)
      event = StripeMock.mock_webhook_event('customer.subscription.deleted', id: 'sub_unknown')
      bypass_event_signature(event.to_json)
      requests = record_stripe_requests

      post '/stripe_event', params: { id: event.id }
      expect(response.code).to eq('200')
      expect(subscription.reload).to be_active
      expect(requests).to eq([[:get, "/v1/events/#{event.id}", {}]])
    end
  end
end
