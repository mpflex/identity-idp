# frozen_string_literal: true

module VeteranStatus
  # Calls the VA Lighthouse Veteran Service History and Eligibility API
  # (GET /service_history) with a VA OAuth access token, and returns a
  # VeteranStatus::ServiceHistoryResult. VA identifies the veteran from the token's launch
  # context, so nothing about the user is sent. Never raises for Faraday errors.
  #
  # The access token must never reach logs or results. Faraday errors can hold the request
  # headers and response body, so they are never interpolated or logged: error reasons come
  # only from VeteranStatus::HttpErrorReason.
  class LighthouseServiceHistoryClient
    SERVICE_NAME = 'va_lighthouse_service_history'
    # VA's documented 404 for a veteran it can't identify. Any other 404, such as the
    # gateway's "Incorrect URI, resource not found", is a configuration error.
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

    # @param [String] access_token from VeteranStatus::LighthouseOauthClient#exchange_code
    # @return [VeteranStatus::ServiceHistoryResult]
    def fetch(access_token:)
      checked_at = @clock.call
      if @base_url.blank?
        return ServiceHistoryResult.error(reason: 'not_configured', checked_at:)
      end
      if access_token.blank?
        return ServiceHistoryResult.error(reason: 'missing_token', checked_at:)
      end

      response = faraday(access_token).get("#{@base_url}/service_history") do |req|
        req.options.context = { service_name: SERVICE_NAME }
      end

      ServiceHistoryResult.from_response_body(response.body, checked_at:)
    rescue Faraday::Error => e
      # Do not log or interpolate e: it can contain the Authorization header.
      if veteran_not_identifiable?(e)
        ServiceHistoryResult.not_found(checked_at:)
      else
        ServiceHistoryResult.error(reason: HttpErrorReason.for(e), checked_at:)
      end
    end

    private

    # Reads only the error titles of a 404 body, never logging it. Accepts VA's
    # { errors: [{ title: }] } shape and a top-level { title: }.
    def veteran_not_identifiable?(err)
      return false unless err.is_a?(Faraday::ResourceNotFound)

      body = err.response_body
      return false unless body.is_a?(Hash)

      errors = body['errors'].is_a?(Array) ? body['errors'] : [body]
      errors.any? do |error|
        error.is_a?(Hash) && error['title'].to_s.strip.downcase.delete_suffix('.') ==
          NOT_IDENTIFIABLE_TITLE
      end
    end

    def faraday(access_token)
      Faraday.new do |conn|
        conn.options.timeout = @timeout

        # Log request metrics
        conn.request :instrumentation, name: 'request_metric.faraday'
        conn.request :authorization, 'Bearer', access_token
        conn.headers['Accept'] = 'application/json'

        # Raise an error subclassing Faraday::Error on 4xx, 5xx, and malformed responses.
        # Must come before :json so it sees the parsed response.
        conn.response :raise_error
        conn.response :json
      end
    end
  end
end
