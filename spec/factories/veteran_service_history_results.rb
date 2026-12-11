FactoryBot.define do
  factory :veteran_service_history_result do
    # Encryption binds to a persisted user, even when only building the result record.
    association :user, strategy: :create
    source { VeteranStatus::ServiceHistoryResult::SOURCE }
    checked_at { Time.zone.now }

    transient do
      result do
        VeteranStatus::ServiceHistoryResult.from_response_body(
          VeteranStatus::Mock::ServiceHistoryMockClient::FOUND_BODY,
          checked_at:,
        )
      end
    end

    trait :empty do
      result do
        VeteranStatus::ServiceHistoryResult.from_response_body({ 'data' => [] }, checked_at:)
      end
    end

    trait :not_found do
      result { VeteranStatus::ServiceHistoryResult.not_found(checked_at:) }
    end

    after(:build) do |record, evaluator|
      record.result = evaluator.result
    end
  end
end
