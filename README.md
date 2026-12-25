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

`invoice.payment_succeeded` can reach the host before Stripe has answered the request that creates the subscription, and its handler then saves the row. Since 0.7.2 `Tang::CreateSubscription` uses that row and succeeds; before, it raised although the customer had paid.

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

`Tang::StripeMailer.customer_card_expiring(subscription, next_charge_at)` tells a customer that the card on their account expires, or has expired, before their next charge. It names the card's brand and last four digits, the month and year it expires and the date of the next charge, and links to the account card page. It mails the customer's email address, and returns no mail when the subscription has no customer, the customer has no email address, or they have no card. An optional third argument, a hash of `stripe_id`, `brand`, `last4`, `exp_month`, `exp_year` and `saved`, is the card the run checked: the email shows that card, and when `saved` is true it returns no mail if the customer's saved card no longer has that id and expiry, so a card replaced before a delayed delivery is not warned about. The next run judges the replacement on its own, and emails about it if it needs one. `Tang::NotifyExpiringCards` sends it; see "Expiring cards" below.

Two things turn it off. `Tang.customer_card_expiring_enabled` (default `true`) is the host's switch, set in `Tang.setup`. `customer_card_expiring_emails_enabled` (boolean, not null, default `true`) on the customer table is each customer's own. A host that installed an earlier version copies `db/migrate/20261211120000_add_customer_card_expiring_emails_enabled.rb` into its own `db/migrate` and runs it.

A host replaces the text by adding its own `app/views/tang/stripe_mailer/customer_card_expiring.html.erb`, which renders instead of the engine's, with `@subscription`, `@customer`, `@card`, `@card_expires_on`, `@card_expired` and `@next_charge_at` to hand. The subject is read from I18n, so a host changes it in its own locale file:

```yaml
en:
  tang:
    stripe_mailer:
      customer_card_expiring:
        subject: Your card is about to expire
```

## Expiring cards

`Tang::NotifyExpiringCards.call(now: Time.current, dry_run: false)` sends the card expiring email to each customer who needs it, at most once per card expiry, and `rake tang:notify_expiring_cards` runs it. Tang fixes no schedule: a host runs the task itself, for example once a day from its scheduler.

The rule: send when the subscription is `active` or `trialing`, not set to cancel and not paused; what Stripe will charge is a card; that card will have expired by the next charge (a card is good through the last day of its expiry month, UTC); and the next charge is within `Tang.card_expiring_lead_time` from now. The lead time is a duration, default `14.days`, set in `Tang.setup`. A card that has already expired is emailed on the same rule. A card on a plan that renews months away waits until the renewal is inside the lead time.

Local records only narrow the list: a customer is considered when their newest subscription is `active` or `trialing` with no pending cancel and no pause, their `customer_card_expiring_emails_enabled` is true, they have an email address, and their saved card's expiry falls within the lead time, unless an email is already recorded for that card's Stripe id, month and year. For each one, one `GET` reads the subscription from Stripe, with its status, cancellation, pause and `current_period_end` (the next charge, or the trial end), and the payment method Stripe will charge, in Stripe's order: the subscription's `default_payment_method`, its `default_source`, the customer's `invoice_settings.default_payment_method`, then the customer's `default_source`. Stripe decides. When the card Stripe will charge is the saved card (the same Stripe id), the saved card's expiry, last four digits and brand are brought up to date from what Stripe returned, so a card Stripe renewed stops being considered; a saved card replaced while Stripe was read is left as its replacement wrote it. When it is another card, the run decides from that card and leaves the saved card as it is; the card an email was sent for is still recorded on the saved card's row, so that card's expiry is not emailed twice. With `Tang.customer_card_expiring_enabled` false the run does nothing.

Before it sends, the run records the card's Stripe id, month and year and the time on the card row, with a conditional update that succeeds for one run only, so two runs at once send one email and running it again sends nothing. A card whose expiry changes is a new expiry, and a card with another Stripe id is a new card: a saved card replaced by one with the same expiry is considered again and judged on what Stripe returns. A record with a month and year and no card id, written by 0.6.0, counts for any card with that expiry, so a customer already warned is not warned again. The record is written first, so a process that dies before sending sends nothing for that expiry. A customer who turned the email off is not recorded. A subscription discounted to nothing still has a next charge and is emailed like any other.

`dry_run: true`, or `DRY_RUN=1` on the task, reads Stripe and reports who would be emailed, and sends and records nothing. The report holds counts (considered, emailed, skipped because the card is fine, skipped for another reason, failed) and customer ids, never an email address, name or card detail. A failure for one customer is reported with their id and the run carries on; the task then exits non-zero.

The record lives in four columns on `tang_cards`: `expiring_email_exp_month`, `expiring_email_exp_year`, `expiring_email_sent_at` and, since 0.7.0, `expiring_email_card_stripe_id`. A host that installed an earlier version copies `db/migrate/20261211130000_add_expiring_email_to_cards.rb` and `db/migrate/20261211150000_add_expiring_email_card_stripe_id_to_cards.rb` into its own `db/migrate` and runs them. Until the second has run, the record is the month and year alone, as in 0.6.0, and nothing is raised.

## Keeping the saved card in step

Stripe can change a card without the host, for example when its card updater renews an expired or reissued card. Since 0.7.0 two webhook events bring the saved card up to date:

- `customer.source.updated`, for a card source whose id is a saved card's `stripe_id`
- `payment_method.automatically_updated`, for a card payment method whose id is a saved card's `stripe_id`

The event is read for the card's id and type only. The card is then read from Stripe as it is now, one `GET`, and `Tang::Card#sync_from_stripe` writes its expiry, last four digits, brand, fingerprint, funding, country and CVC check (for a card payment method, from `card.checks`), and for a card source its name and address, saving only when something differs. An event for a card no row holds, or for something that is not a card, makes no Stripe request. A card Stripe no longer has changes nothing. Neither handler writes to Stripe, creates or destroys a card row, sends an email or touches the expiring email record, so a renewed card simply stops being considered by the run.

A third event, `customer.updated`, makes the saved card follow the customer's default card. It is acted on only when the event's `previous_attributes` include `default_source` and the customer has a saved card; Stripe sends this event for every change to a customer, and any other change returns at once with no Stripe request. The customer is read from Stripe as it is now with `default_source` expanded, one `GET`, so a late event cannot move the card back. When that default is a card with another Stripe id, the saved card's row is pointed at it: the new id and that card's details, its CVC check included even when Stripe has none, on the same row, with `sync_from_stripe`. If another event repoints the row while Stripe is read, the write is refused, and the row is reloaded and Stripe read again, at most three reads in all. When it is the same card, its details are brought up to date. The expiring email record is left as it is: it names the old card, so the run judges the new one on its own. A customer with no saved card gets none, and a default that is gone or is not a card, or a deleted customer, changes nothing. A customer whose default card is removed keeps the old row until they save a card.

The saved card follows the customer's `default_source` only. It does not follow a payment method set on a subscription or in the customer's `invoice_settings.default_payment_method`, which Stripe charges first; the run still reads all four places from Stripe before any send, so no wrong email results, but whether such a customer is considered still depends on the saved card's expiry, and a reminder can be missed when the charged card expires sooner.

A host whose webhook endpoint in Stripe listens to selected events adds these three to its list. Until it does, the handlers are never called and the saved card is kept as before; the run still reads Stripe before every send.

## Payment failed emails

Stripe sends `invoice.payment_failed` once per failed attempt, so an invoice retried four times arrives four times. Since 0.6.0 each of the two payment failed emails, `customer_payment_failed` and `admin_payment_failed`, is sent at most once per invoice: on the first failed attempt that has a charge, whichever attempt that is and in whatever order the events arrive. Later attempts on the same invoice, including one made by hand, send nothing more. Each attempt is still recorded as before, with its charge, and the subscription still moves to `past_due`. Another invoice gets its own emails. In earlier versions both emails went out on every failed attempt.

What turns each off is unchanged: `customer_payment_failed_emails_enabled` on the customer table for the customer's email, and `Tang.admin_payment_failed_enabled` for the admin's. An email that is off is not recorded, so if it is turned on while the invoice is still being retried, the next failed attempt sends it. An attempt with no charge sends and records nothing.

Stripe can still attempt an invoice after its subscription has ended. Since 0.7.1 a failed attempt on a subscription that is `canceled` or `unpaid` is recorded with its charge, leaves the subscription's status as it is, and sends and records neither email. Earlier versions raised `AASM::InvalidTransition` there.

The record lives in two columns on `tang_invoices`, `customer_payment_failed_email_sent_at` and `admin_payment_failed_email_sent_at`, each written with a conditional update that succeeds for one handler only, before the email is handed over. If sending raises, that column is cleared and the error is raised on, so a later attempt can send. A payment does not clear either column. A host that installed an earlier version copies `db/migrate/20261211140000_add_payment_failed_emails_to_invoices.rb` into its own `db/migrate` and runs it. Until it has, both emails go out on every failed attempt, as before, and nothing is raised.

## Publishing

```
gem build tang.gemspec
gem push tang-x.x.x.gem
npm publish
```


