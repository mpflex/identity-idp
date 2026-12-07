# frozen_string_literal: true

module VeteranStatus
  # Calls the VA Lighthouse Veteran Confirmation API (POST /status) and returns a
  # VeteranStatus::ConfirmationResult. Never raises for Faraday errors.
  #
  # PII and the API key must never reach logs or results. Faraday 2 errors can hold the
  # request headers (including apiKey) and the response body (which can echo PII), so this
  # class never interpolates or logs the exception, its message, inspect output, or response.
  # Error reasons are derived only from the exception class and HTTP status, never from the
  # VA response body.
  class LighthouseConfirmationClient
    SERVICE_NAME = 'va_lighthouse_veteran_confirmation'
    ERROR_REASONS = %w[
      timeout
      connection_failed
      bad_request
      unauthorized
      forbidden
      not_found
      rate_limited
      client_error
      server_error
      invalid_json
      unexpected_error
    ].freeze

    STATUS_REASONS = {
      400 => 'bad_request',
      401 => 'unauthorized',
      403 => 'forbidden',
      # A 404 means a wrong URI, not an unmatched person: in the VA sandbox (2026-12-01) an
      # unmatched person returned 200 with PERSON_NOT_FOUND. So a 404 is a configuration error.
      404 => 'not_found',
      429 => 'rate_limited',
    }.freeze

    def initialize(
      api_key: IdentityConfig.store.va_lighthouse_confirmation_api_key,
      base_url: IdentityConfig.store.va_lighthouse_confirmation_base_url,
      timeout: IdentityConfig.store.va_lighthouse_confirmation_request_timeout,
      clock: -> { Time.zone.now }
    )
      @api_key = api_key
      @base_url = base_url
      @timeout = timeout
      @clock = clock
    end

    # @return [VeteranStatus::ConfirmationResult]
    def confirm(
      first_name:,
      last_name:,
      birth_date:,
      street_address_line1:,
      city:,
      state:,
      zip_code:,
      country:,
      middle_name: nil,
      street_address_line2: nil
    )
      checked_at = @clock.call

      if @base_url.blank? || @api_key.blank?
        return ConfirmationResult.error(reason: 'unexpected_error', checked_at:)
      end

      body = request_body(
        first_name:,
        middle_name:,
        last_name:,
        birth_date:,
        street_address_line1:,
        street_address_line2:,
        city:,
        state:,
        zip_code:,
        country:,
      )

      response = faraday.post(url, body, headers) do |req|
        req.options.context = { service_name: SERVICE_NAME }
      end

      ConfirmationResult.from_response_body(response.body, checked_at:)
    rescue Faraday::Error => e
      # Do not log or interpolate e: it can contain the apiKey header and PII from the body.
      ConfirmationResult.error(reason: error_reason(e), checked_at:)
    end

    private

    def url
      "#{@base_url.delete_suffix('/')}/status"
    end

    def headers
      { 'apiKey' => @api_key, 'Accept' => 'application/json' }
    end

    def request_body(
      first_name:,
      middle_name:,
      last_name:,
      birth_date:,
      street_address_line1:,
      street_address_line2:,
      city:,
      state:,
      zip_code:,
      country:
    )
      {
        firstName: first_name,
        middleName: middle_name,
        lastName: last_name,
        birthDate: birth_date.respond_to?(:iso8601) ? birth_date.iso8601 : birth_date,
        streetAddressLine1: street_address_line1,
        streetAddressLine2: street_address_line2,
        city:,
        state:,
        zipCode: zip_code,
        country:,
      }.compact
    end

    def faraday
      Faraday.new do |conn|
        conn.options.timeout = @timeout

        # Log request metrics
        conn.request :instrumentation, name: 'request_metric.faraday'

        # Raise an error subclassing Faraday::Error on 4xx, 5xx, and malformed responses.
        # Must come before :json so it sees the parsed response.
        conn.response :raise_error

        conn.request :json
        conn.response :json
      end
    end

    # Order matters: Faraday::TimeoutError is a subclass of Faraday::ServerError.
    def error_reason(err)
      if timeout_error?(err)
        'timeout'
      elsif err.is_a?(Faraday::ConnectionFailed) || err.is_a?(Faraday::SSLError)
        'connection_failed'
      elsif err.is_a?(Faraday::ParsingError)
        status = err.response_status
        status.is_a?(Integer) && status >= 400 ? reason_for_status(status) : 'invalid_json'
      elsif err.is_a?(Faraday::NilStatusError)
        'server_error'
      elsif err.response_status
        reason_for_status(err.response_status)
      else
        'unexpected_error'
      end
    end

    def timeout_error?(err)
      err.is_a?(Faraday::TimeoutError) ||
        (err.is_a?(Faraday::ConnectionFailed) && err.wrapped_exception.is_a?(Net::OpenTimeout))
    end

    def reason_for_status(status)
      return STATUS_REASONS[status] if STATUS_REASONS.key?(status)

      case status
      when 400..499 then 'client_error'
      when 500..599 then 'server_error'
      else 'unexpected_error'
      end
    end
  end
end
