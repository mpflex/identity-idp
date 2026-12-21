# frozen_string_literal: true

module VeteranStatus
  # Calls VA's OAuth-backed verification API. Every endpoint identifies the veteran from
  # the token's launch context, never demographics. The connection is shared, but bearer
  # headers are per-request so the client retains no token in its default headers.
  # Faraday exceptions can carry request credentials; only fixed error reasons escape.
  class LighthouseVerificationClient
    SERVICE_NAME = 'va_lighthouse_verification'
    STATUS_SOURCE = 'va_lighthouse_veteran_verification'
    NOT_IDENTIFIABLE_TITLE = 'veteran not identifiable'

    def initialize(
      base_url: IdentityConfig.store.va_lighthouse_verification_base_url,
      timeout: IdentityConfig.store.va_lighthouse_verification_request_timeout,
      clock: -> { Time.zone.now }
    )
      @base_url = base_url.to_s.delete_suffix('/')
      @timeout = timeout
      @clock = clock
    end

    def service_history(access_token:)
      checked_at = @clock.call
      reason = configuration_error(access_token)
      return ServiceHistoryResult.error(reason:, checked_at:) if reason

      ServiceHistoryResult.from_response_body(get('service_history', access_token), checked_at:)
    rescue Faraday::Error => e
      if veteran_not_identifiable?(e)
        ServiceHistoryResult.not_found(checked_at:)
      else
        ServiceHistoryResult.error(reason: HttpErrorReason.for(e), checked_at:)
      end
    end
    # Compatibility name for the original Service History client interface.
    alias_method :fetch, :service_history

    # The combined rating only: the summary endpoint and its narrower scope, which unlike
    # GET /disability_rating carry no diagnoses.
    def disability_rating(access_token:)
      checked_at = @clock.call
      reason = configuration_error(access_token)
      return DisabilityRatingResult.error(reason:, checked_at:) if reason

      DisabilityRatingResult.from_response_body(
        get('summary/disability_rating', access_token), checked_at:
      )
    rescue Faraday::Error => e
      if veteran_not_identifiable?(e)
        DisabilityRatingResult.not_found(checked_at:)
      else
        DisabilityRatingResult.error(reason: HttpErrorReason.for(e), checked_at:)
      end
    end

    def status(access_token:)
      checked_at = @clock.call
      reason = configuration_error(access_token)
      return status_error(reason, checked_at:) if reason

      body = get('status', access_token)
      data = body['data'] if body.is_a?(Hash)
      attributes = data['attributes'] if data.is_a?(Hash)
      ConfirmationResult.from_response_body(attributes, checked_at:).with(source: STATUS_SOURCE)
    rescue Faraday::Error => e
      if status_not_identifiable?(e)
        ConfirmationResult.new(
          status: :not_confirmed, reason: 'PERSON_NOT_FOUND', source: STATUS_SOURCE, checked_at:,
        )
      else
        status_error(HttpErrorReason.for(e), checked_at:)
      end
    end

    private

    def configuration_error(access_token)
      return 'not_configured' if @base_url.blank?
      return 'missing_token' if access_token.blank?
    end

    def status_error(reason, checked_at:)
      ConfirmationResult.error(reason:, checked_at:).with(source: STATUS_SOURCE)
    end

    def get(path, access_token)
      faraday.get("#{@base_url}/#{path}") do |req|
        req.headers['Authorization'] = "Bearer #{access_token}"
        req.options.context = { service_name: SERVICE_NAME }
      end.body
    end

    # Reads only documented 404 fields; the body and exception are never retained or logged.
    def veteran_not_identifiable?(err)
      api_errors(err).any? { |error| normalized(error['title']) == NOT_IDENTIFIABLE_TITLE }
    end

    def status_not_identifiable?(err)
      veteran_not_identifiable?(err) || api_errors(err).any? do |error|
        normalized(error['title']) == 'system error' &&
          normalized(error['detail']) == 'no data found for id or demographics'
      end
    end

    def api_errors(err)
      return [] unless err.is_a?(Faraday::ResourceNotFound)

      body = err.response_body
      return [] unless body.is_a?(Hash)

      errors = body['errors'].is_a?(Array) ? body['errors'] : [body]
      errors.select { |error| error.is_a?(Hash) }
    end

    def normalized(value)
      value.to_s.strip.downcase.delete_suffix('.')
    end

    def faraday
      @faraday ||= Faraday.new do |conn|
        conn.options.timeout = @timeout
        conn.request :instrumentation, name: 'request_metric.faraday'
        conn.headers['Accept'] = 'application/json'
        # Must precede :json so error classification sees the parsed body.
        conn.response :raise_error
        conn.response :json, content_type: /\bjson$/
      end
    end
  end
end
