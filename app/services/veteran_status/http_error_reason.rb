# frozen_string_literal: true

module VeteranStatus
  # Maps a Faraday error to a fixed, loggable reason. Only the exception class and HTTP status
  # are used: never the message, response body or headers, which can hold credentials,
  # tokens or PII.
  module HttpErrorReason
    STATUS_REASONS = {
      400 => 'bad_request',
      401 => 'unauthorized',
      403 => 'forbidden',
      404 => 'not_found',
      429 => 'rate_limited',
    }.freeze

    REASONS = [
      'timeout',
      'connection_failed',
      *STATUS_REASONS.values,
      'client_error',
      'server_error',
      'invalid_json',
      'unexpected_error',
    ].freeze

    module_function

    # Order matters: Faraday::TimeoutError is a subclass of Faraday::ServerError.
    #
    # @param [Faraday::Error] err
    # @return [String] one of REASONS
    def for(err)
      if timeout_error?(err)
        'timeout'
      elsif err.is_a?(Faraday::ConnectionFailed) || err.is_a?(Faraday::SSLError)
        'connection_failed'
      elsif err.is_a?(Faraday::ParsingError)
        status = err.response_status
        status.is_a?(Integer) && status >= 400 ? for_status(status) : 'invalid_json'
      elsif err.is_a?(Faraday::NilStatusError)
        'server_error'
      elsif err.response_status
        for_status(err.response_status)
      else
        'unexpected_error'
      end
    end

    def timeout_error?(err)
      err.is_a?(Faraday::TimeoutError) ||
        (err.is_a?(Faraday::ConnectionFailed) && err.wrapped_exception.is_a?(Net::OpenTimeout))
    end

    def for_status(status)
      return STATUS_REASONS[status] if STATUS_REASONS.key?(status)

      case status
      when 400..499 then 'client_error'
      when 500..599 then 'server_error'
      else 'unexpected_error'
      end
    end
  end
end
