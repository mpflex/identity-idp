FactoryBot.define do
  factory :user_consent_veteran_status do
    user
    consent_type { UserConsentVeteranStatus::RETRIEVE }
    target_app { nil }
    is_revoked { false }

    trait :share do
      consent_type { UserConsentVeteranStatus::SHARE }
      target_app { "urn:gov:gsa:openidconnect:sp:fake:#{SecureRandom.hex(4)}" }
    end
  end
end
