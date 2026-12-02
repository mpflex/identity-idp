require 'rails_helper'

RSpec.describe VeteranStatus::UserLock do
  let(:user) { create(:user) }

  it 'uses a FOR NO KEY UPDATE row lock' do
    expect(described_class::CLAUSE).to eq('FOR NO KEY UPDATE')
  end

  describe '.acquire!' do
    it 'locks the user row with the clause' do
      expect(User).to receive(:lock).with('FOR NO KEY UPDATE').and_call_original

      User.transaction { described_class.acquire!(user) }
    end

    it 'raises ArgumentError outside a transaction' do
      allow(User.connection).to receive(:transaction_open?).and_return(false)
      expect(User).not_to receive(:lock)

      expect { described_class.acquire!(user) }
        .to raise_error(ArgumentError, 'VeteranStatus::UserLock requires an open transaction')
    end

    it 'returns a fresh copy of the user, not the given object' do
      locked = User.transaction { described_class.acquire!(user) }

      expect(locked).to eq(user)
      expect(locked).not_to equal(user)
    end
  end
end
