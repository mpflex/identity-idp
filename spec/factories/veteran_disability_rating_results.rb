FactoryBot.define do
  factory :veteran_disability_rating_result do
    # Encryption binds to a persisted user, even when only building the result record.
    association :user, strategy: :create
    source { VeteranStatus::DisabilityRatingResult::SOURCE }
    checked_at { Time.zone.now }

    transient do
      result do
        VeteranStatus::DisabilityRatingResult.from_response_body(
          VeteranStatus::Mock::VerificationMockClient::DISABILITY_RATING_BODY,
          checked_at:,
        )
      end
    end

    trait :no_rating do
      result do
        VeteranStatus::DisabilityRatingResult.from_response_body(
          { 'data' => { 'attributes' => { 'combined_disability_rating' => nil } } },
          checked_at:,
        )
      end
    end

    trait :not_found do
      result { VeteranStatus::DisabilityRatingResult.not_found(checked_at:) }
    end

    after(:build) do |record, evaluator|
      record.result = evaluator.result
    end
  end
end
