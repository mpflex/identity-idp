FactoryBot.define do
  factory :veteran_status_result do
    # The encrypted result is bound to user_id, so the user must be persisted and assigned
    # before the result is encrypted (see after(:build)).
    association :user, strategy: :create
    source { VeteranStatus::ConfirmationResult::SOURCE }
    checked_at { Time.zone.now }

    transient do
      result { { status: :confirmed, reason: nil } }
    end

    trait :not_confirmed do
      result { { status: :not_confirmed, reason: 'PERSON_NOT_FOUND' } }
    end

    after(:build) do |record, evaluator|
      record.result = evaluator.result
    end
  end
end
