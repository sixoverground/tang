# tang
Stripe subscriptions

[![Gem Version](https://badge.fury.io/rb/tang.svg)](https://badge.fury.io/rb/tang)
[![Build Status](https://travis-ci.org/sixoverground/tang.svg?branch=master)](https://travis-ci.org/sixoverground/tang)
[![Code Climate](https://codeclimate.com/github/sixoverground/tang/badges/gpa.svg)](https://codeclimate.com/github/sixoverground/tang)
[![Test Coverage](https://codeclimate.com/github/sixoverground/tang/badges/coverage.svg)](https://codeclimate.com/github/sixoverground/tang/coverage)
[![Issue Count](https://codeclimate.com/github/sixoverground/tang/badges/issue_count.svg)](https://codeclimate.com/github/sixoverground/tang)

## Cancelling a subscription

`Tang::CancelSubscription` has two modes.

```ruby
# Cancel now, as before. The default.
Tang::CancelSubscription.call(subscription)

# Cancel when the current period ends. The status is left alone until Stripe
# deletes the subscription.
Tang::CancelSubscription.call(subscription, at_period_end: true)

# Either mode can pass Stripe's cancellation details.
Tang::CancelSubscription.call(subscription, at_period_end: true,
                                            cancellation_details: { feedback: 'unused', comment: 'Not needed now' })

# Undo a pending cancel. A subscription with none is left alone.
Tang::ResumeSubscription.call(subscription)
```

A Stripe error in either service is added to `subscription.errors`; nothing is raised. `subscription.cancel_pending?` is true while a cancel is scheduled. The engine's own account and admin screens still cancel immediately.

`tang_subscriptions` has two columns for this, `cancel_at` (when the subscription will end) and `canceled_at` (when the cancel was requested, or when it ended), both copied from Stripe, including by `rake tang:import_stripe`. A host that installed an earlier version copies the migration that adds them, `db/migrate/20261209120000_add_cancellation_dates_to_subscriptions.rb`, into its own `db/migrate` and runs it.

Enable `customer.subscription.updated` on the host's Stripe webhook endpoint, beside `customer.subscription.deleted`. The updated handler stores `cancel_at` and `canceled_at`, so a cancel scheduled or undone in the Stripe Dashboard reaches the host; it changes nothing else on the row. Stripe does not deliver events in order, so the handler reads the dates from the subscription as Stripe has it now, with one `GET`, rather than from the event, and writes nothing back to Stripe. The deleted handler marks the row `canceled` without calling Stripe, since the subscription is already gone there. An event for a subscription the host does not have is answered 200 and ignored.

## Pausing a subscription

`Tang::PauseSubscription` pauses collection with Stripe's `pause_collection`; `Tang::UnpauseSubscription` clears it.

```ruby
# Pause until a date. behavior is Stripe's: 'void' (the default),
# 'keep_as_draft' or 'mark_uncollectible'. resumes_at: nil pauses until unpaused.
Tang::PauseSubscription.call(subscription, resumes_at: 2.months.from_now)

# Clear the pause. Billing carries on from the current cycle.
Tang::UnpauseSubscription.call(subscription)

# Clear the pause and restart the billing cycle now with no proration, so the
# customer is charged at once.
Tang::UnpauseSubscription.call(subscription, bill_now: true)

# Either service merges metadata into the same Stripe request.
Tang::PauseSubscription.call(subscription, resumes_at: nil, metadata: { pause_reason: 'seasonal' })
```

A Stripe error is added to `subscription.errors`; nothing is raised. Pausing changes neither the status nor `cancel_at`, and unpausing a subscription that is not paused makes no Stripe request. `subscription.paused?` is true while `pause_behavior` is set on a subscription that has not been canceled. How long a pause may last, who may pause, and what a paused customer can use are the host's to decide.

`tang_subscriptions` has two columns for this, `pause_behavior` and `pause_resumes_at`, copied from Stripe, including by `rake tang:import_stripe`. A host that installed an earlier version copies `db/migrate/20261209130000_add_pause_collection_to_subscriptions.rb` into its own `db/migrate` and runs it. The `customer.subscription.updated` handler stores and clears both columns from the subscription as Stripe has it now, so a pause that Stripe ends by itself at `resumes_at`, or one changed in the Dashboard, reaches the host.

Since 0.3.0 the `before_update` sync writes a subscription back to Stripe only when its plan, quantity or trial end changed, its coupon changed, or `end_trial_now` is set. Saving a status, either cancellation date or either pause column makes no Stripe request. A host that relied on any other save updating Stripe calls `Tang::UpdateSubscription.call(subscription)` itself.

## The card expiring email

`Tang::StripeMailer.customer_card_expiring(subscription, next_charge_at)` tells a customer that the card on their account expires, or has expired, before their next charge. It names the card's brand and last four digits, the month and year it expires and the date of the next charge, and links to the account card page. It mails the customer's email address, and returns no mail when the subscription has no customer, the customer has no email address, or they have no card. Nothing in tang sends it yet.

Two things turn it off. `Tang.customer_card_expiring_enabled` (default `true`) is the host's switch, set in `Tang.setup`. `customer_card_expiring_emails_enabled` (boolean, not null, default `true`) on the customer table is each customer's own. A host that installed an earlier version copies `db/migrate/20261211120000_add_customer_card_expiring_emails_enabled.rb` into its own `db/migrate` and runs it.

A host replaces the text by adding its own `app/views/tang/stripe_mailer/customer_card_expiring.html.erb`, which renders instead of the engine's, with `@subscription`, `@customer`, `@card`, `@card_expires_on`, `@card_expired` and `@next_charge_at` to hand. The subject is read from I18n, so a host changes it in its own locale file:

```yaml
en:
  tang:
    stripe_mailer:
      customer_card_expiring:
        subject: Your card is about to expire
```

## Publishing

```
gem build tang.gemspec
gem push tang-x.x.x.gem
npm publish
```


