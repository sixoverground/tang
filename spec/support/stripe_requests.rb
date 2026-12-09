# Records every request the Stripe client sends to stripe-ruby-mock, as
# [method, path, params], so a spec can assert what reached Stripe and what
# did not. Call it after StripeMock.start.
#
# A block, when given, receives (method, path, params, data) and returns the
# response data to use instead, for a field the mock does not model.
module StripeRequests
  def record_stripe_requests(&respond)
    requests = []
    allow(StripeMock.instance).to receive(:mock_request).and_wrap_original do |original, method, url, **options|
      params = Stripe::Util.symbolize_names(options[:params] || {})
      requests << [method, url, params]
      response, api_key = original.call(method, url, **options)
      response = response.class.new(respond.call(method, url, params, response.data)) if respond
      [response, api_key]
    end
    requests
  end

  # stripe-ruby-mock ignores pause_collection on an update; Stripe returns
  # the pause it set, or none once it is cleared with ''. Pass it as the
  # block of record_stripe_requests.
  def stripe_keeps_pause_collection(method, _path, params, data)
    return data unless method == :post && params.key?(:pause_collection)

    data.merge(pause_collection: params[:pause_collection].presence)
  end

  # A subscription that exists in stripe-ruby-mock, and its local record.
  # Creating the plan creates it in the mock too.
  def create_stripe_backed_subscription(stripe_helper, **attributes)
    plan = FactoryBot.create(:plan)
    stripe_customer = Stripe::Customer.create(source: stripe_helper.generate_card_token, plan: plan.stripe_id)
    FactoryBot.create(:subscription, plan: plan, stripe_id: stripe_customer.subscriptions.first.id, **attributes)
  end
end

RSpec.configure do |config|
  config.include StripeRequests
end
