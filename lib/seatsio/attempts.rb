require "rest-client"
require "net/http"
require "openssl"
require "zlib"
require "json"

module Seatsio
  module Attempts
    NEVER_SENT_FAILURES = [
      RestClient::Exceptions::OpenTimeout,
      RestClient::SSLCertificateNotVerified,
      SocketError,
      Errno::ECONNREFUSED,
      Errno::EHOSTUNREACH,
      Errno::ENETUNREACH,
      Errno::EADDRNOTAVAIL
    ]

    LOST_RESPONSE_FAILURES = [
      RestClient::Exceptions::Timeout,
      RestClient::ServerBrokeConnection,
      SystemCallError,
      IOError,
      Timeout::Error,
      OpenSSL::SSL::SSLError,
      Net::HTTPBadResponse,
      Net::HTTPHeaderSyntaxError,
      Net::ProtocolError,
      Zlib::Error
    ]

    STATUSES_ANSWERED_BEFORE_THE_WRITE = [401, 403, 407, 429]

    module_function

    def response_of(error)
      return nil if error.is_a?(RestClient::Exceptions::Timeout)
      error.response if error.is_a?(RestClient::ExceptionWithResponse)
    end

    def never_sent?(error)
      NEVER_SENT_FAILURES.any? { |failure| error.is_a?(failure) }
    end

    def lost_response?(error)
      !never_sent?(error) && LOST_RESPONSE_FAILURES.any? { |failure| error.is_a?(failure) }
    end

    def network_failure?(error)
      never_sent?(error) || lost_response?(error)
    end

    def client_timer_fired?(error)
      error.is_a?(RestClient::Exceptions::ReadTimeout) && !error.original_exception.is_a?(Errno::ETIMEDOUT)
    end

    def outcome_is_unknown_after(response, outcome_was_unknown)
      return outcome_was_unknown if STATUSES_ANSWERED_BEFORE_THE_WRITE.include?(response.code)
      unknown = response.code < 400 || response.code >= 500 || key_in_use?(response)
      unknown || (outcome_was_unknown && !key_was_handled?(response))
    end

    def server_asked_to_retry_later?(response)
      response.code == 429 || key_in_use?(response)
    end

    def key_in_use?(response)
      response.code == 409 && error_codes(response).include?("IDEMPOTENCY_KEY_IN_USE")
    end

    def key_was_honoured?(response)
      key_status(response) == "executed"
    end

    def key_was_ignored?(response)
      key_status(response) == "ignored"
    end

    def key_was_handled?(response)
      !key_status(response).empty? && !key_was_ignored?(response)
    end

    def key_status(response)
      response.headers[:idempotency_key_status].to_s.strip.downcase
    end

    def retry_after_seconds(response)
      value = response.headers[:retry_after].to_s.strip
      value.match?(/\A\d+\z/) ? value.to_i : 0
    end

    def error_codes(response)
      errors_of(response).map { |error| error["code"] }
    end

    def errors_of(response)
      body = JSON.parse(response.body)
      errors = body.is_a?(Hash) ? body["errors"] : nil
      errors.is_a?(Array) ? errors.select { |error| error.is_a?(Hash) } : []
    rescue JSON::ParserError
      []
    end
  end
end
