require 'rails_helper'

module Tang
  RSpec.describe Card, type: :model do
    let(:stripe_helper) { StripeMock.create_test_helper }
    before { StripeMock.start }
    after { StripeMock.stop }

    it 'has a valid factory' do
      expect(FactoryBot.create(:card)).to be_valid
    end

    it 'is invalid without a customer' do
      expect(FactoryBot.build(:card, customer: nil)).to be_invalid
    end

    it 'is invalid without a name' do
      expect(FactoryBot.build(:card, name: nil)).to be_invalid
    end

    it 'is invalid without last4' do
      expect(FactoryBot.build(:card, last4: nil)).to be_invalid
    end

    it 'is invalid without an expiration month' do
      expect(FactoryBot.build(:card, exp_month: nil)).to be_invalid
    end

    it 'is invalid without an expiration year' do
      expect(FactoryBot.build(:card, exp_year: nil)).to be_invalid
    end

    it 'is invalid without an address zip' do
      expect(FactoryBot.build(:card, address_zip: nil)).to be_invalid
    end

    it 'can be updated from stripe' do
      card = FactoryBot.create(:card)

      stripe_customer = Stripe::Customer.create(id: 'test_customer_sub')
      card_token = stripe_helper.generate_card_token(last4: '1123', exp_month: 11, exp_year: 2017, address_zip: '90210')
      stripe_card = Stripe::Customer.create_source(
        stripe_customer.id,
        { source: card_token }
      )

      card.update_from_stripe(stripe_card)
      expect(card.last4).to eq(stripe_card.last4)
    end

    describe '#sync_from_stripe' do
      let(:card) { FactoryBot.create(:card, name: 'John', address_zip: '90210', exp_month: 1, exp_year: 2027) }
      let(:stripe_card) do
        Stripe::Card.construct_from(id: 'card_new', object: 'card', exp_month: 5, exp_year: 2030, last4: '1881',
                                    brand: 'Discover', funding: 'credit', country: 'US', fingerprint: 'fp_1',
                                    name: 'Jane', address_zip: '10001')
      end

      it 'takes a card object, name and address included, and leaves the record alone' do
        card.update_columns(expiring_email_exp_month: 1, expiring_email_exp_year: 2027)

        card.sync_from_stripe(stripe_card)

        expect(card.reload.slice(:stripe_id, :exp_month, :exp_year, :last4, :brand, :name, :address_zip).values)
          .to eq(['card_new', 5, 2030, '1881', 'Discover', 'Jane', '10001'])
        expect([card.expiring_email_exp_month, card.expiring_email_exp_year]).to eq([1, 2027])
      end

      it "takes a card payment method's card, and keeps the name and address" do
        method = Stripe::PaymentMethod.construct_from(
          id: 'pm_new', object: 'payment_method', type: 'card',
          billing_details: { name: 'Jane' }, card: { exp_month: 6, exp_year: 2031, last4: '5555', brand: 'mastercard' }
        )

        card.sync_from_stripe(method)

        expect(card.reload.slice(:stripe_id, :exp_month, :exp_year, :last4, :brand, :name, :address_zip).values)
          .to eq(['pm_new', 6, 2031, '5555', 'mastercard', 'John', '90210'])
      end

      it "takes a new card's CVC check, from a card payment method's checks, or null when it has none" do
        card.update_columns(cvc_check: 'pass')
        checked = { id: 'pm_new', object: 'payment_method', type: 'card', card: { checks: { cvc_check: 'fail' } } }

        card.sync_from_stripe(Stripe::PaymentMethod.construct_from(checked))
        expect(card.reload.cvc_check).to eq('fail')
        card.sync_from_stripe(Stripe::PaymentMethod.construct_from(checked.merge(id: 'pm_other', card: { last4: '1' })))
        expect(card.reload.cvc_check).to be_nil
      end

      it 'writes nothing when nothing differs, or for something that is not a card' do
        card.sync_from_stripe(stripe_card)

        expect { card.sync_from_stripe(stripe_card) }.not_to(change { card.reload.updated_at })
        bank = Stripe::BankAccount.construct_from(id: 'ba_1', object: 'bank_account', last4: '6789')
        expect { card.sync_from_stripe(bank) }.not_to(change { card.reload.attributes })
      end

      it 'changes nothing when the card is replaced while Stripe is read' do
        blank = (Card::CARD_FIELDS + Card::SOURCE_FIELDS + %w[cvc_check]).to_h { |field| [field.to_sym, nil] }
        replacement = Stripe::Card.construct_from(blank.merge(id: 'card_replacement', object: 'card', exp_month: 9,
                                                              exp_year: 2033, last4: '0005', brand: 'Amex',
                                                              name: 'Jane', address_zip: '10001'))
        old_id = card.stripe_id
        replaced = nil

        # The block stands in for the Stripe read: the replacement is saved
        # while it runs, and it returns the old card, renewed.
        Card.sync_from_stripe(old_id) do
          Card.find(card.id).update_from_stripe(replacement)
          replaced = card.reload.attributes
          Stripe::Card.construct_from(stripe_card.to_hash.merge(id: old_id))
        end

        expect(card.reload.slice(:stripe_id, :exp_month, :exp_year, :last4, :brand).values)
          .to eq(['card_replacement', 9, 2033, '0005', 'Amex'])
        expect(card.attributes).to eq(replaced)
      end
    end
  end
end
