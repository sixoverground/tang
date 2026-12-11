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

      it 'writes nothing when nothing differs, or for something that is not a card' do
        card.sync_from_stripe(stripe_card)

        expect { card.sync_from_stripe(stripe_card) }.not_to(change { card.reload.updated_at })
        bank = Stripe::BankAccount.construct_from(id: 'ba_1', object: 'bank_account', last4: '6789')
        expect { card.sync_from_stripe(bank) }.not_to(change { card.reload.attributes })
      end
    end
  end
end
