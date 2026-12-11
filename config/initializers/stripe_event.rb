StripeEvent.event_filter = lambda do |params|
  return nil if Tang::StripeWebhook.exists?(stripe_id: params[:id])

  Tang::StripeWebhook.create!(stripe_id: params[:id])
  Stripe::Event.retrieve(params[:id])
end

StripeEvent.configure do |events|
  # Disputes

  events.subscribe 'charge.dispute.created' do |event|
    dispute = event.data.object
    # TODO: create actual dispute model
    charge = Tang::Charge.find_by(stripe_id: dispute.charge)
    if Tang.delayed_email
      Tang::StripeMailer.admin_dispute_created(charge).deliver_later
    else
      Tang::StripeMailer.admin_dispute_created(charge).deliver_now
    end
  end

  # events.subscribe 'charge.dispute.updated' do |event|
  #   dispute = event.data.object
  # end

  # events.subscribe 'charge.dispute.closed' do |event|
  #   dispute = event.data.object
  # end

  # Subscription lifecycle

  events.subscribe 'invoice.created' do |event|
    Tang::CreateInvoice.call(event)
  end

  events.subscribe('invoice.payment_succeeded') do |event|
    invoice = event.data.object
    charge = Tang::PayInvoice.call(invoice)
    if charge.present?
      if charge.customer.present? && charge.customer.customer_payment_success_emails_enabled
        if Tang.delayed_email
          Tang::StripeMailer.customer_payment_succeeded(charge).deliver_later
        else
          Tang::StripeMailer.customer_payment_succeeded(charge).deliver_now
        end
      end

      if Tang.admin_payment_succeeded_enabled
        if Tang.delayed_email
          Tang::StripeMailer.admin_payment_succeeded(charge).deliver_later
        else
          Tang::StripeMailer.admin_payment_succeeded(charge).deliver_now
        end
      end
    end
  end

  # Subscription lifecycle errors

  # Stripe sends this event once per failed attempt. Every attempt still
  # records its charge, but each email goes out once per invoice. An email
  # that is turned off is checked first and not recorded, so it can still go
  # out on a later attempt once it is turned on.
  events.subscribe('invoice.payment_failed') do |event|
    invoice = event.data.object
    charge = Tang::FailInvoice.call(invoice)
    if charge.present?
      if charge.customer.present? && charge.customer.customer_payment_failed_emails_enabled
        charge.invoice.deliver_once(:customer_payment_failed_email_sent_at) do
          mail = Tang::StripeMailer.customer_payment_failed(charge)
          Tang.delayed_email ? mail.deliver_later : mail.deliver_now
        end
      end

      if Tang.admin_payment_failed_enabled
        charge.invoice.deliver_once(:admin_payment_failed_email_sent_at) do
          mail = Tang::StripeMailer.admin_payment_failed(charge)
          Tang.delayed_email ? mail.deliver_later : mail.deliver_now
        end
      end
    end
  end

  # Stores a pending cancel and a pause (or their removal) and nothing else.
  # Stripe does not deliver events in order, so a late event can carry stale
  # state: both are read from the subscription as Stripe has it now, not from
  # the event. Retrieving it is the only Stripe request; nothing is written
  # back.
  events.subscribe('customer.subscription.updated') do |event|
    subscription = Tang::Subscription.find_by(stripe_id: event.data.object.id)
    if subscription.present?
      subscription.assign_stripe_state(Stripe::Subscription.retrieve(subscription.stripe_id))
      subscription.save
    end
  end

  # The subscription is already gone in Stripe, so the local record is closed
  # without calling Stripe.
  events.subscribe('customer.subscription.deleted') do |event|
    stripe_subscription = event.data.object
    subscription = Tang::Subscription.find_by(stripe_id: stripe_subscription.id)
    if subscription.present?
      subscription.assign_stripe_cancellation(stripe_subscription)
      subscription.may_mark_canceled? ? subscription.mark_canceled! : subscription.save
    end
  end
end
