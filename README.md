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

Since 0.3.0 the `before_update` sync writes a subscription back to Stripe only when its plan, quantity or trial end changed, its coupon changed, or `end_trial_now` is set. Saving a status or either cancellation date makes no Stripe request. A host that relied on any other save updating Stripe calls `Tang::UpdateSubscription.call(subscription)` itself.

## Publishing

```
gem build tang.gemspec
gem push tang-x.x.x.gem
npm publish
```


