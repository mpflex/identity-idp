# frozen_string_literal: true

module VeteranStatus
  # Row lock on a user that serializes veteran status writes: recording a result,
  # granting retrieve consent and revoking retrieval.
  #
  # FOR NO KEY UPDATE blocks other writers of veteran status for the user without blocking
  # inserts into tables that reference users (which take FOR KEY SHARE).
  module UserLock
    CLAUSE = 'FOR NO KEY UPDATE'

    # Locks the user's row. Must be called inside a transaction; the lock is held until the
    # transaction ends.
    #
    # @param [User] user
    # @return [User] a fresh, locked copy of the user, so the caller's object is not reloaded
    # @raise [ArgumentError] if no transaction is open, since the lock would be released at once
    def self.acquire!(user)
      unless User.connection.transaction_open?
        raise ArgumentError, 'VeteranStatus::UserLock requires an open transaction'
      end

      User.lock(CLAUSE).find(user.id)
    end
  end
end
