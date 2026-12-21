require "rest-client"
require "seatsio/exception"
require "seatsio/attempts"
require "seatsio/retry_clock"
require "base64"
require "cgi"
require "uri"
require "json"
require "securerandom"

module Seatsio
  class RequestSentAtMostOnce < RestClient::Request
    def net_http_object(hostname, port)
      http = super
      http.max_retries = 0
      http.ignore_eof = false
      http
    end
  end

  class HttpClient
    attr_reader :max_retries, :clock

    def initialize(secret_key, workspace_key, base_url, max_retries, timeout: 10, clock: RetryClock.new)
      @secret_key = Base64.encode64(secret_key)
      @workspace_key = workspace_key
      @base_url = base_url
      @max_retries = max_retries
      @timeout = timeout
      @clock = clock
    end

    def execute(method, endpoint, payload, raw = false)
      call = Call.new(self, method, request_options(method, endpoint, payload))
      response = call.execute
      return response if raw
      call.parse(response)
    end

    def get_raw(endpoint, params = {})
      payload = { :params => params }
      execute(:get, endpoint, payload, true)
    end

    def get(endpoint, params = {})
      payload = { :params => params }
      execute(:get, endpoint, payload)
    end

    def post(endpoint, payload = {})
      execute(:post, endpoint, payload)
    end

    def delete(endpoint, payload = {})
      execute(:delete, endpoint, payload)
    end

    private

    def request_options(method, endpoint, payload)
      headers = { :Authorization => "Basic #{@secret_key}" }
      headers[:'X-Client-Lib'] = "ruby"
      unless @workspace_key.nil?
        headers[:'X-Workspace-Key'] = @workspace_key
      end

      url = "#{@base_url}/#{endpoint}"

      if payload.include? :params
        params = payload[:params]
        if params.is_a? Hash
          headers[:params] = params
        else
          url += "?" + params
        end
      end

      request_options = { method: method, url: url, headers: headers, timeout: @timeout }

      if Call.write?(method)
        payload.delete :params
        request_options[:payload] = payload.to_json
      end
      request_options
    end
  end

  class Call
    MAX_RETRY_AFTER_SECONDS = 30
    MAX_TOTAL_WAIT_SECONDS = 60
    RETRY_DEADLINE_SECONDS = 5 * 60
    MAX_RETRIES_AFTER_A_FAILURE = 2
    WRITE_METHODS = [:post, :delete]

    Setback = Struct.new(:failure, :cause, :retry_after, :server_asked_to_retry_later, keyword_init: true)

    def self.write?(method)
      WRITE_METHODS.include?(method)
    end

    def initialize(http_client, method, request_options)
      @http_client = http_client
      @method = method
      @url = request_options[:url]
      @write = Call.write?(method)
      @idempotency_key = SecureRandom.uuid if @write
      @request_options = @write ? as_write(request_options) : request_options
    end

    def execute
      start_retrying
      while true
        begin
          return RequestSentAtMostOnce.execute(@request_options)
        rescue StandardError => error
          setback = setback_from(error)
        end
        wait_before_retrying(setback)
      end
    end

    def parse(response)
      JSON.parse(response) unless response.empty?
    rescue JSON::ParserError
      raise with_outcome(Exception::SeatsioException.new("Response to #{description} is not valid JSON"), true)
    end

    private

    def as_write(request_options)
      headers = request_options[:headers].merge(:'Idempotency-Key' => @idempotency_key)
      request_options.merge(headers: headers, max_redirects: 0)
    end

    def description
      "#{@method.to_s.upcase} #{@url}"
    end

    def max_retries_after_a_failure
      [MAX_RETRIES_AFTER_A_FAILURE, @http_client.max_retries].min
    end

    def should_retry?(response)
      return true if Attempts.server_asked_to_retry_later?(response)
      return false if response.code < 500
      !@write || Attempts.key_was_honoured?(response)
    end

    def could_run_a_write_that_may_have_run_again?(response)
      @write && @outcome_is_unknown && Attempts.key_was_ignored?(response)
    end

    def should_retry_network_failure?(error)
      Attempts.never_sent?(error) || (!@write && !Attempts.client_timer_fired?(error))
    end

    def clock
      @http_client.clock
    end

    def start_retrying
      @started_at = clock.now
      @retry_count = 0
      @retries_after_a_failure = 0
      @waited = 0
      @outcome_is_unknown = false
    end

    def setback_from(error)
      response = Attempts.response_of(error)
      return setback_from_response(response, error) if response
      raise error unless Attempts.network_failure?(error)
      setback_from_network_failure(error)
    end

    def setback_from_response(response, error)
      @outcome_is_unknown = Attempts.outcome_is_unknown_after(response, @outcome_is_unknown)
      setback = Setback.new(
        failure: exception_for(response),
        cause: error,
        retry_after: Attempts.retry_after_seconds(response),
        server_asked_to_retry_later: Attempts.server_asked_to_retry_later?(response)
      )
      give_up(setback) unless should_retry?(response) && !could_run_a_write_that_may_have_run_again?(response)
      setback
    end

    def setback_from_network_failure(error)
      @outcome_is_unknown ||= Attempts.lost_response?(error)
      setback = Setback.new(
        failure: exception_for_network_failure(error),
        cause: error,
        retry_after: 0,
        server_asked_to_retry_later: false
      )
      give_up(setback) unless should_retry_network_failure?(error)
      setback
    end

    def wait_before_retrying(setback)
      give_up(setback) if used_up_the_retries_after_a_failure?(setback)
      delay = delay_before_retry(setback.retry_after)
      give_up(setback) if delay.nil?
      clock.sleep(delay)
      give_up(setback) if past_the_retry_deadline?(clock.now)
      @waited += delay
      @retry_count += 1
      @retries_after_a_failure += 1 unless setback.server_asked_to_retry_later
    end

    def give_up(setback)
      raise with_outcome(setback.failure, @outcome_is_unknown), cause: setback.cause
    end

    def used_up_the_retries_after_a_failure?(setback)
      !setback.server_asked_to_retry_later && @retries_after_a_failure >= max_retries_after_a_failure
    end

    def past_the_retry_deadline?(time)
      time - @started_at > RETRY_DEADLINE_SECONDS
    end

    def delay_before_retry(retry_after)
      remaining_wait = MAX_TOTAL_WAIT_SECONDS - @waited
      return nil if @retry_count >= @http_client.max_retries || remaining_wait <= 0
      return nil if retry_after > MAX_RETRY_AFTER_SECONDS || retry_after > remaining_wait
      delay = [[backoff_delay(@retry_count), retry_after].max, remaining_wait].min
      return nil if past_the_retry_deadline?(clock.now + delay)
      delay
    end

    def backoff_delay(retry_count)
      full_delay = (2 ** (retry_count + 2)) / 10.0
      rand((full_delay / 2)..full_delay)
    end

    def with_outcome(exception, outcome_is_unknown)
      exception.with_outcome(@idempotency_key, @write && outcome_is_unknown)
    end

    def exception_for(response)
      if response.code == 404
        Exception::NotFoundException.new(response)
      elsif response.code == 429
        Exception::RateLimitExceededException.new(response)
      elsif Attempts.error_codes(response).include?("BEST_AVAILABLE_OBJECTS_NOT_FOUND")
        Exception::BestAvailableObjectsNotFoundException.new(response)
      else
        Exception::SeatsioException.new(response)
      end
    end

    def exception_for_network_failure(error)
      if error.is_a?(RestClient::Exceptions::Timeout)
        Exception::SeatsioException.new("Timeout ERROR")
      elsif error.is_a?(SocketError)
        Exception::SeatsioException.new("Failed to connect to backend")
      else
        Exception::SeatsioException.new("Error while executing #{description}: #{error.message}")
      end
    end
  end
end
