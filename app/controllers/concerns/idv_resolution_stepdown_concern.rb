# frozen_string_literal: true

module IdvResolutionStepdownConcern
  extend ActiveSupport::Concern

  def request_has_stepped_down?
    resolved_authn_context_result&.idv_resolution_stepdown_eligible? &&
      user_session[:idv_resolution_stepdown].present?
  end

  def idv_resolution_stepdown_pii
    return @idv_resolution_stepdown_pii if defined?(@idv_resolution_stepdown_pii)

    data = user_session[:idv_resolution_stepdown]
    return if data.blank?
    return if data[:issuer] != current_sp&.issuer
    return if data[:encrypted_pii].blank?

    pii_json = SessionEncryptor.new.kms_decrypt(data[:encrypted_pii])
    Pii::Attributes.new_from_hash(JSON.parse(pii_json, symbolize_names: true))
  end

  # @return [ActiveSupport::TimeWithZone, nil] when the person stepped down for the current
  #   service provider
  def idv_resolution_stepdown_time
    data = user_session[:idv_resolution_stepdown]
    return if data.blank? || data[:issuer] != current_sp&.issuer

    Time.zone.parse(data[:stepped_down_at].to_s) if data[:stepped_down_at].present?
  end

  def handle_identity_resolution_stepdown
    user_session[:idv_resolution_stepdown] = {
      issuer: current_sp.issuer,
      encrypted_pii: SessionEncryptor.new.kms_encrypt(pii_to_be_stored.to_json),
      # The consent the person gives on the next screen must be newer than this, so an older
      # consent to the same service provider never approves the stepped-down attributes.
      stepped_down_at: Time.zone.now.iso8601,
      document_capture_session_uuid: idv_session.document_capture_session_uuid,
    }

    idv_session.clear

    redirect_to sp_session_request_url_with_updated_params, allow_other_host: true
  end

  def pii_to_be_stored
    idv_session.pii_from_doc.to_h.merge(
      ssn: idv_session.ssn,
      **idv_session.updated_user_address.to_h,
    ).compact_blank
  end

  def retry_stepdown?
    idv_session.stepdown_attempts.to_i < IdentityConfig.store.idv_stepdown_max_attempts
  end

  def increment_stepdown_counter
    idv_session.stepdown_attempts = idv_session.stepdown_attempts.to_i + 1
  end

  def identity_resolution_stepdown_eligible?
    resolved_authn_context_result.idv_resolution_stepdown_eligible?
  end
end
