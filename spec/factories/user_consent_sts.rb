FactoryBot.define do
  factory :user_consent_sts do
    user
    target_issuer { "urn:gov:gsa:openidconnect:sp:target:#{SecureRandom.hex(4)}" }
    actor_issuer { "urn:gov:gsa:openidconnect:sp:actor:#{SecureRandom.hex(4)}" }
    is_revoked { false }
  end
end
