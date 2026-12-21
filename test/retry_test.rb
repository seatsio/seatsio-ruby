require 'test_helper'
require 'support/fake_server'
require 'support/fake_clock'

class RetryTest < Minitest::Test
  include FakeResponses

  V4_UUID = /\A\h{8}-\h{4}-4\h{3}-[89ab]\h{3}-\h{12}\z/

  def setup
    @server = FakeServer.new
    @clock = FakeClock.new
    @other_servers = []
  end

  def teardown
    @server.close
    @other_servers.each(&:close)
    assert_equal(0, @server.unexpected_requests)
  end

  def client(max_retries = 5, url: @server.url, timeout: 10)
    Seatsio::HttpClient.new("aSecretKey", nil, url, max_retries, timeout: timeout, clock: @clock)
  end

  def call(client, method)
    case method
    when :get then client.get("x")
    when :post then client.post("x")
    else client.delete("x")
    end
  end

  def sent_keys
    @server.requests.map { |request| request.header("Idempotency-Key") }
  end

  def other_server(**options)
    server = FakeServer.new(**options)
    @other_servers << server
    server
  end

  def attempts_failing_with(*errors)
    remaining = errors.dup
    real_execute = Seatsio::RequestSentAtMostOnce.method(:execute)
    Seatsio::RequestSentAtMostOnce.define_singleton_method(:execute) do |args, &block|
      error = remaining.shift
      raise error if error
      real_execute.call(args, &block)
    end
    yield
  ensure
    Seatsio::RequestSentAtMostOnce.singleton_class.send(:remove_method, :execute)
  end

  def connect_timeout
    RestClient::Exceptions::OpenTimeout.new(nil, Net::OpenTimeout.new)
  end

  def socket_timeout
    RestClient::Exceptions::ReadTimeout.new(nil, Errno::ETIMEDOUT.new)
  end

  def test_every_attempt_of_a_post_sends_the_same_v4_key
    @server.enqueue(respond(429))
    @server.enqueue(respond_json(200, {}))

    client.post("x")

    assert_equal(2, sent_keys.length)
    assert_match(V4_UUID, sent_keys[0])
    assert_equal(sent_keys[0], sent_keys[1])
  end

  def test_a_delete_sends_a_v4_key
    @server.enqueue(respond(204))

    client.delete("x")

    assert_match(V4_UUID, sent_keys[0])
  end

  def test_two_calls_send_different_keys
    @server.enqueue(respond(204))
    @server.enqueue(respond(204))

    client.post("x")
    client.post("x")

    refute_equal(sent_keys[0], sent_keys[1])
  end

  def test_a_read_sends_no_key
    @server.enqueue(respond_json(200, {}))

    client.get("x")

    assert_nil(sent_keys[0])
  end

  [301, 302, 303, 307, 308].each do |status|
    define_method("test_a_#{status}_redirect_on_a_write_is_not_followed") do
      @server.enqueue(respond(status, "", { "Location" => "#{@server.url}/y" }))

      e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

      assert_equal(1, @server.requests.length)
      assert_true(e.outcome_is_unknown?)
    end
  end

  [:get, :delete].each do |method|
    define_method("test_the_http_library_does_not_resend_a_#{method}_itself") do
      @server.enqueue(reset_connection)

      assert_raises(Seatsio::Exception::SeatsioException) { call(client(0), method) }

      assert_equal(1, @server.requests.length)
    end
  end

  def test_a_server_error_on_a_write_that_the_server_executed_under_its_key_is_retried_with_the_same_key
    @server.enqueue(executed_server_error(503))
    @server.enqueue(respond_json(200, { "ok" => true }))

    assert_equal({ "ok" => true }, client.post("x"))

    assert_equal(2, sent_keys.length)
    assert_equal(sent_keys[0], sent_keys[1])
  end

  def test_the_key_status_is_read_without_regard_to_case_and_surrounding_spaces
    @server.enqueue(respond(500, "", { "Idempotency-Key-Status" => " Executed " }))
    @server.enqueue(respond(204))

    client.post("x")

    assert_equal(2, @server.requests.length)
  end

  [nil, "ignored", "replayed"].each do |key_status|
    [500, 502, 503, 504].each do |status|
      define_method("test_a_#{status}_on_a_write_with_key_status_#{key_status || 'missing'}_is_not_retried") do
        @server.enqueue(respond(status, "", key_status ? { "Idempotency-Key-Status" => key_status } : {}))

        e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

        assert_equal(1, @server.requests.length)
        assert_true(e.outcome_is_unknown?)
        assert_equal([], @clock.sleeps)
      end
    end
  end

  def test_a_server_error_on_a_read_is_retried
    @server.enqueue(respond(502))
    @server.enqueue(respond_json(200, { "ok" => true }))

    assert_equal({ "ok" => true }, client.get("x"))
    assert_equal(2, @server.requests.length)
  end

  [:get, :post, :delete].each do |method|
    define_method("test_a_#{method}_that_was_never_sent_is_retried") do
      port = unused_port
      late_server = nil
      @clock.on_sleep = lambda do
        if late_server.nil?
          late_server = other_server_on(port)
          late_server.enqueue(respond_json(200, {}))
        end
      end

      call(client(url: "http://127.0.0.1:#{port}"), method)

      assert_equal(1, late_server.requests.length)
      assert_equal(1, @clock.sleeps.length)
    end
  end

  def other_server_on(port)
    server = FakeServer.new(port)
    @other_servers << server
    server
  end

  LOST_RESPONSES = {
    "connection_closed" => -> { FakeResponses.close_without_response },
    "connection_reset" => -> { FakeResponses.reset_connection },
    "truncated_body" => -> { FakeResponses.truncated_body },
    "undecodable_body" => -> { FakeResponses.undecodable_body },
    "bad_status_line" => -> { FakeResponses.bad_status_line }
  }

  LOST_RESPONSES.merge("read_timeout" => -> { FakeResponses.hang(1) }).each do |name, lost_response|
    [:post, :delete].each do |method|
      define_method("test_a_#{name}_on_a_#{method}_is_not_retried") do
        @server.enqueue(lost_response.call)

        e = assert_raises(Seatsio::Exception::SeatsioException) { call(client(timeout: 0.3), method) }

        assert_equal(1, @server.requests.length)
        assert_true(e.outcome_is_unknown?)
        assert_equal(sent_keys[0], e.idempotency_key)
        assert_equal([], @clock.sleeps)
      end
    end
  end

  LOST_RESPONSES.each do |name, lost_response|
    define_method("test_a_#{name}_on_a_read_is_retried") do
      @server.enqueue(lost_response.call)
      @server.enqueue(respond_json(200, { "ok" => true }))

      assert_equal({ "ok" => true }, client.get("x"))
      assert_equal(2, @server.requests.length)
      assert_equal(1, @clock.sleeps.length)
    end
  end

  def test_a_lost_response_keeps_the_original_error_as_cause
    @server.enqueue(reset_connection)

    e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

    assert_kind_of(SystemCallError, e.cause)
  end

  { "before_the_response" => -> { FakeResponses.hang(1) },
    "while_the_body_streams_in" => -> { FakeResponses.stall_mid_body(1) } }.each do |name, timeout|
    define_method("test_a_read_that_times_out_#{name}_is_not_retried") do
      @server.enqueue(timeout.call)

      e = assert_raises(Seatsio::Exception::SeatsioException) { client(timeout: 0.3).get("x") }

      assert_equal("Timeout ERROR", e.message)
      assert_equal(1, @server.requests.length)
      assert_equal([], @clock.sleeps)
    end
  end

  def test_a_read_whose_socket_timed_out_is_retried
    @server.enqueue(respond_json(200, { "ok" => true }))

    attempts_failing_with(socket_timeout) do
      assert_equal({ "ok" => true }, client.get("x"))
    end

    assert_equal(1, @clock.sleeps.length)
  end

  def test_a_write_whose_socket_timed_out_is_not_retried_and_has_an_unknown_outcome
    attempts_failing_with(socket_timeout) do
      e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }
      assert_true(e.outcome_is_unknown?)
    end

    assert_equal([], @clock.sleeps)
  end

  [:get, :post].each do |method|
    define_method("test_a_#{method}_whose_connect_timed_out_is_retried_and_has_a_known_outcome") do
      @server.enqueue(respond_json(200, {}))

      attempts_failing_with(connect_timeout) { call(client, method) }

      assert_equal(1, @server.requests.length)
      assert_equal(1, @clock.sleeps.length)
    end
  end

  { "a_failed_dns_lookup" => SocketError,
    "an_unreachable_host" => Errno::EHOSTUNREACH,
    "an_unreachable_network" => Errno::ENETUNREACH,
    "an_unavailable_local_address" => Errno::EADDRNOTAVAIL }.each do |name, error_class|
    [:get, :post].each do |method|
      define_method("test_a_#{method}_that_failed_with_#{name}_is_retried_and_has_a_known_outcome") do
        @server.enqueue(respond_json(200, {}))

        attempts_failing_with(error_class.new) { call(client, method) }

        assert_equal(1, @server.requests.length)
        assert_equal(1, @clock.sleeps.length)
      end
    end

    define_method("test_a_write_that_failed_with_#{name}_every_time_has_a_known_outcome") do
      error = error_class.new

      e = attempts_failing_with(error) { assert_raises(Seatsio::Exception::SeatsioException) { client(0).post("x") } }

      assert_false(e.outcome_is_unknown?)
      assert_same(error, e.cause)
    end
  end

  def test_a_failed_dns_lookup_is_reported_as_a_failure_to_connect
    e = attempts_failing_with(SocketError.new) { assert_raises(Seatsio::Exception::SeatsioException) { client(0).get("x") } }

    assert_equal("Failed to connect to backend", e.message)
  end

  { "a_malformed_header" => -> { Net::HTTPHeaderSyntaxError.new("bad header") },
    "a_protocol_error" => -> { Net::ProtocolError.new("bad protocol") },
    "an_io_error" => -> { IOError.new("stream closed") },
    "a_timeout_outside_rest_client" => -> { Timeout::Error.new("timed out") } }.each do |name, new_error|
    define_method("test_a_write_that_failed_with_#{name}_is_not_retried_and_has_an_unknown_outcome") do
      error = new_error.call

      e = attempts_failing_with(error) { assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") } }

      assert_true(e.outcome_is_unknown?)
      assert_same(error, e.cause)
      assert_equal("Error while executing POST #{@server.url}/x: #{error.message}", e.message)
      assert_equal([], @clock.sleeps)
    end
  end

  def test_a_write_whose_connect_timed_out_every_time_has_a_known_outcome
    attempts_failing_with(connect_timeout, connect_timeout, connect_timeout) do
      e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }
      assert_equal("Timeout ERROR", e.message)
      assert_false(e.outcome_is_unknown?)
    end
  end

  def test_an_error_that_is_not_a_network_failure_is_raised_as_is
    attempts_failing_with(ArgumentError.new("bad argument")) do
      assert_raises(ArgumentError) { client.post("x") }
    end

    assert_equal([], @clock.sleeps)
  end

  { "an_untrusted_certificate" => [:untrusted, "127.0.0.1"],
    "a_certificate_for_another_host" => [:trusted, "localhost"] }.each do |name, (tls, host)|
    define_method("test_a_write_that_failed_certificate_verification_with_#{name}_was_never_sent_and_is_retried") do
      server = other_server(tls: tls)

      e = assert_raises(Seatsio::Exception::SeatsioException) { client(2, url: "https://#{host}:#{server.port}").post("x") }

      assert_equal([], server.requests)
      assert_equal(2, @clock.sleeps.length)
      assert_false(e.outcome_is_unknown?)
      assert_kind_of(RestClient::SSLCertificateNotVerified, e.cause)
    end
  end

  def test_a_tls_error_after_the_handshake_on_a_write_is_not_retried_and_has_an_unknown_outcome
    server = other_server(tls: :trusted)
    server.enqueue(bad_tls_record)

    e = assert_raises(Seatsio::Exception::SeatsioException) { client(url: server.url).post("x") }

    assert_equal(1, server.requests.length)
    assert_true(e.outcome_is_unknown?)
    assert_equal([], @clock.sleeps)
  end

  def test_a_tls_error_after_the_handshake_on_a_read_is_retried
    server = other_server(tls: :trusted)
    server.enqueue(bad_tls_record)
    server.enqueue(respond_json(200, { "ok" => true }))

    assert_equal({ "ok" => true }, client(url: server.url).get("x"))
    assert_equal(2, server.requests.length)
    assert_equal(1, @clock.sleeps.length)
  end

  def test_a_tls_handshake_that_times_out_was_never_sent_and_is_retried
    server = SilentServer.new
    begin
      e = assert_raises(Seatsio::Exception::SeatsioException) { client(url: server.url, timeout: 0.3).post("x") }

      assert_equal("Timeout ERROR", e.message)
      assert_false(e.outcome_is_unknown?)
      assert_equal(2, @clock.sleeps.length)
    ensure
      server.close
    end
  end

  def test_a_conflict_whose_body_is_not_a_json_object_is_raised_without_a_retry
    @server.enqueue(respond(409, "[\"IDEMPOTENCY_KEY_IN_USE\"]", { "Content-Type" => "application/json" }))

    assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

    assert_equal(1, @server.requests.length)
  end

  def test_a_key_in_use_is_retried_with_the_same_key
    @server.enqueue(respond_error(409, "IDEMPOTENCY_KEY_IN_USE", { "Idempotency-Key-Status" => "in-use" }))
    @server.enqueue(respond_json(200, { "ok" => true }))

    assert_equal({ "ok" => true }, client.post("x"))

    assert_equal(2, sent_keys.length)
    assert_equal(sent_keys[0], sent_keys[1])
  end

  def test_another_client_error_is_not_retried
    @server.enqueue(respond_error(400, "SOME_ERROR"))

    assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

    assert_equal(1, @server.requests.length)
  end

  def test_a_not_found_is_a_not_found_exception
    @server.enqueue(respond_error(404, "CHART_NOT_FOUND"))

    e = assert_raises(Seatsio::Exception::NotFoundException) { client.post("x") }

    assert_equal(404, e.message.code)
  end

  def test_best_available_objects_not_found_is_its_own_exception
    @server.enqueue(respond_error(400, "BEST_AVAILABLE_OBJECTS_NOT_FOUND"))

    assert_raises(Seatsio::Exception::BestAvailableObjectsNotFoundException) { client.post("x") }
  end

  ["[]", "{\"errors\": null}", "{\"errors\": [\"a\", 1]}", "not json"].each_with_index do |body, i|
    define_method("test_an_error_body_of_an_unexpected_shape_#{i}_is_a_seatsio_exception") do
      @server.enqueue(respond(400, body, { "Content-Type" => "application/json" }))

      e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

      assert_equal(Seatsio::Exception::SeatsioException, e.class)
      assert_false(e.outcome_is_unknown?)
    end
  end

  def test_backoff_delays_are_jittered_within_half_and_full_exponential_delay
    6.times { @server.enqueue(respond(429)) }
    full_delays = [0.4, 0.8, 1.6, 3.2, 6.4]
    seed = 42
    same_random_numbers = Random.new(seed)
    previous_seed = srand(seed)

    begin
      assert_raises(Seatsio::Exception::RateLimitExceededException) { client.get("x") }
    ensure
      srand(previous_seed)
    end

    assert_equal(full_delays.map { |full_delay| same_random_numbers.rand((full_delay / 2)..full_delay) }, @clock.sleeps)
    full_delays.each_with_index do |full_delay, i|
      assert_operator(@clock.sleeps[i], :>, full_delay / 2)
      assert_operator(@clock.sleeps[i], :<, full_delay)
    end
  end

  def test_retry_after_is_honored
    @server.enqueue(respond(429, "", { "Retry-After" => "3" }))
    @server.enqueue(respond(500, "", { "Idempotency-Key-Status" => "executed", "Retry-After" => "4" }))
    @server.enqueue(respond_error(409, "IDEMPOTENCY_KEY_IN_USE", { "Retry-After" => "5" }))
    @server.enqueue(respond(204))

    client.delete("x")

    assert_equal(4, @server.requests.length)
    assert_equal([3, 4, 5], @clock.sleeps)
  end

  def test_a_retry_after_that_is_not_a_number_of_seconds_falls_back_to_the_backoff
    @server.enqueue(respond(429, "", { "Retry-After" => "Wed, 21 Oct 2026 07:28:00 GMT" }))
    @server.enqueue(respond(204))

    client.get("x")

    assert_between(@clock.sleeps[0], 0.2, 0.4)
  end

  def test_a_retry_after_of_more_than_30_seconds_on_rate_limiting_is_not_waited_for
    @server.enqueue(respond(429, "", { "Retry-After" => "31" }))

    assert_raises(Seatsio::Exception::RateLimitExceededException) { client.get("x") }

    assert_equal(1, @server.requests.length)
    assert_equal([], @clock.sleeps)
  end

  def test_a_retry_after_of_more_than_30_seconds_on_a_key_in_use_is_not_waited_for
    @server.enqueue(respond_error(409, "IDEMPOTENCY_KEY_IN_USE", { "Retry-After" => "31" }))

    e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

    assert_true(e.outcome_is_unknown?)
    assert_equal([], @clock.sleeps)
  end

  def test_rate_limiting_gives_up_after_max_retries
    4.times { @server.enqueue(respond(429)) }

    e = assert_raises(Seatsio::Exception::RateLimitExceededException) { client(3).post("x") }

    assert_equal(429, e.message.code)
    assert_equal(4, @server.requests.length)
    assert_equal(3, @clock.sleeps.length)
  end

  def test_a_request_the_server_was_not_ready_for_is_retried_5_times_by_default
    3.times { @server.enqueue(respond(429)) }
    3.times { @server.enqueue(respond_error(409, "IDEMPOTENCY_KEY_IN_USE")) }

    assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

    assert_equal(6, @server.requests.length)
  end

  def test_a_failure_other_than_rate_limiting_is_retried_at_most_twice
    3.times { @server.enqueue(respond(500)) }

    assert_raises(Seatsio::Exception::SeatsioException) { client.get("x") }

    assert_equal(3, @server.requests.length)
  end

  def test_a_request_that_is_never_sent_is_retried_at_most_twice
    assert_raises(Seatsio::Exception::SeatsioException) { client(url: "http://127.0.0.1:#{unused_port}").post("x") }

    assert_equal(2, @clock.sleeps.length)
  end

  def test_a_max_retries_below_2_also_limits_the_retries_after_other_failures
    2.times { @server.enqueue(respond(500)) }

    assert_raises(Seatsio::Exception::SeatsioException) { client(1).get("x") }

    assert_equal(2, @server.requests.length)
  end

  def test_retries_after_rate_limiting_or_a_key_in_use_do_not_use_up_the_retries_after_other_failures
    @server.enqueue(respond(429))
    @server.enqueue(executed_server_error)
    @server.enqueue(respond_error(409, "IDEMPOTENCY_KEY_IN_USE"))
    @server.enqueue(executed_server_error)
    @server.enqueue(respond(204))

    client.post("x")

    assert_equal(5, @server.requests.length)
  end

  def test_retries_after_other_failures_count_towards_max_retries
    @server.enqueue(respond(500))
    @server.enqueue(respond(500))
    3.times { @server.enqueue(respond(429)) }

    assert_raises(Seatsio::Exception::RateLimitExceededException) { client(4).get("x") }

    assert_equal(5, @server.requests.length)
  end

  def test_max_retries_0_turns_off_retries
    @server.enqueue(respond(429))

    assert_raises(Seatsio::Exception::RateLimitExceededException) { client(0).get("x") }

    assert_equal(1, @server.requests.length)
  end

  def test_max_retries_0_turns_off_retries_of_a_request_that_was_never_sent
    e = assert_raises(Seatsio::Exception::SeatsioException) { client(0, url: "http://127.0.0.1:#{unused_port}").post("x") }

    assert_equal([], @clock.sleeps)
    assert_false(e.outcome_is_unknown?)
    assert_kind_of(Errno::ECONNREFUSED, e.cause)
  end

  def test_no_retry_starts_more_than_5_minutes_after_the_call_started
    @clock.on_sleep = -> { @clock.advance(299.9 - @clock.now) if @clock.sleeps.length == 1 }
    3.times { @server.enqueue(respond(429)) }

    assert_raises(Seatsio::Exception::RateLimitExceededException) { client.get("x") }

    assert_equal(2, @server.requests.length)
    assert_equal(1, @clock.sleeps.length)
  end

  def test_no_attempt_is_sent_when_the_deadline_passed_during_the_wait
    @clock.on_sleep = -> { @clock.advance(301) }
    @server.enqueue(respond(429))

    assert_raises(Seatsio::Exception::RateLimitExceededException) { client.get("x") }

    assert_equal(1, @server.requests.length)
    assert_equal(1, @clock.sleeps.length)
  end

  def test_the_waits_of_one_call_add_up_to_at_most_60_seconds
    10.times { @server.enqueue(respond(429, "", { "Retry-After" => "25" })) }

    assert_raises(Seatsio::Exception::RateLimitExceededException) { client(10).get("x") }

    assert_equal([25, 25], @clock.sleeps)
    assert_equal(3, @server.requests.length)
  end

  def test_the_last_wait_is_shortened_to_stay_within_60_seconds
    @server.enqueue(respond(429, "", { "Retry-After" => "30" }))
    @server.enqueue(respond(429, "", { "Retry-After" => "28" }))
    @server.enqueue(respond(429))
    @server.enqueue(respond(429))
    @server.enqueue(respond(204))

    client(10).get("x")

    assert_equal(4, @clock.sleeps.length)
    assert_in_delta(60 - @clock.sleeps[0..2].sum, @clock.sleeps[3], 0.0001)
  end

  def test_a_failure_after_60_seconds_of_waits_is_not_retried
    @server.enqueue(respond(429, "", { "Retry-After" => "30" }))
    @server.enqueue(respond(429, "", { "Retry-After" => "30" }))
    @server.enqueue(respond(429))

    assert_raises(Seatsio::Exception::RateLimitExceededException) { client(10).get("x") }

    assert_equal(3, @server.requests.length)
    assert_equal([30, 30], @clock.sleeps)
  end

  def test_a_write_that_keeps_failing_without_a_definite_answer_has_an_unknown_outcome
    3.times { @server.enqueue(executed_server_error) }

    e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

    assert_equal(3, @server.requests.length)
    assert_true(e.outcome_is_unknown?)
    assert_equal(sent_keys[0], e.idempotency_key)
  end

  def test_a_write_rejected_with_another_client_error_has_a_known_outcome
    @server.enqueue(respond_error(400, "SOME_ERROR", { "Idempotency-Key-Status" => "executed" }))

    e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

    assert_false(e.outcome_is_unknown?)
    assert_match(V4_UUID, e.idempotency_key)
  end

  def test_a_client_error_after_a_server_error_makes_the_outcome_known
    @server.enqueue(executed_server_error)
    @server.enqueue(respond_error(400, "SOME_ERROR", { "Idempotency-Key-Status" => "executed" }))

    e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

    assert_false(e.outcome_is_unknown?)
  end

  [nil, "ignored"].each do |key_status|
    define_method("test_a_client_error_with_key_status_#{key_status || 'missing'}_after_a_server_error_keeps_the_outcome_unknown") do
      @server.enqueue(executed_server_error)
      @server.enqueue(respond_error(400, "SOME_ERROR", key_status ? { "Idempotency-Key-Status" => key_status } : {}))

      e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

      assert_true(e.outcome_is_unknown?)
    end
  end

  def test_a_write_with_an_unknown_outcome_is_not_retried_once_the_key_is_ignored
    @server.enqueue(executed_server_error)
    @server.enqueue(respond(429, "", { "Idempotency-Key-Status" => "ignored" }))

    e = assert_raises(Seatsio::Exception::RateLimitExceededException) { client.post("x") }

    assert_equal(2, @server.requests.length)
    assert_true(e.outcome_is_unknown?)
  end

  def test_rate_limiting_with_an_ignored_key_on_a_write_with_a_known_outcome_is_retried
    @server.enqueue(respond(429, "", { "Idempotency-Key-Status" => "ignored" }))
    @server.enqueue(respond(204))

    client.post("x")

    assert_equal(2, @server.requests.length)
  end

  [401, 403, 407].each do |status|
    define_method("test_a_#{status}_after_a_server_error_keeps_the_outcome_unknown") do
      @server.enqueue(executed_server_error)
      @server.enqueue(respond(status))

      e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

      assert_true(e.outcome_is_unknown?)
    end

    define_method("test_a_write_that_was_only_refused_with_a_#{status}_has_a_known_outcome") do
      @server.enqueue(respond(status))

      e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

      assert_false(e.outcome_is_unknown?)
    end
  end

  def test_rate_limiting_after_a_server_error_keeps_the_outcome_unknown
    @server.enqueue(executed_server_error)
    @server.enqueue(respond(429))

    e = assert_raises(Seatsio::Exception::RateLimitExceededException) { client(1).post("x") }

    assert_true(e.outcome_is_unknown?)
  end

  def test_a_write_that_was_only_rate_limited_has_a_known_outcome
    @server.enqueue(respond(429))

    e = assert_raises(Seatsio::Exception::RateLimitExceededException) { client(0).post("x") }

    assert_false(e.outcome_is_unknown?)
  end

  def test_a_read_whose_successful_response_is_not_json_is_a_seatsio_exception_with_a_known_outcome
    @server.enqueue(respond(200, "not json", { "Content-Type" => "application/json" }))

    e = assert_raises(Seatsio::Exception::SeatsioException) { client.get("x") }

    assert_false(e.outcome_is_unknown?)
    assert_nil(e.idempotency_key)
    assert_equal(1, @server.requests.length)
  end

  def test_a_write_whose_successful_response_is_not_json_is_not_retried_and_has_an_unknown_outcome
    @server.enqueue(respond(200, "not json", { "Content-Type" => "application/json" }))

    e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

    assert_true(e.outcome_is_unknown?)
    assert_equal(sent_keys[0], e.idempotency_key)
    assert_equal(1, @server.requests.length)
  end

  def test_a_read_never_has_an_unknown_outcome
    3.times { @server.enqueue(respond(500)) }

    e = assert_raises(Seatsio::Exception::SeatsioException) { client.get("x") }

    assert_false(e.outcome_is_unknown?)
    assert_nil(e.idempotency_key)
  end

  def test_a_server_error_stays_unknown_when_the_wait_limit_stops_the_retries
    @server.enqueue(respond(500, "", { "Idempotency-Key-Status" => "executed", "Retry-After" => "31" }))

    e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }

    assert_true(e.outcome_is_unknown?)
    assert_equal([], @clock.sleeps)
  end

  def test_a_server_error_stays_unknown_when_the_next_attempt_is_never_sent
    @server.enqueue(executed_server_error)

    attempts_failing_with(nil, connect_timeout, connect_timeout) do
      e = assert_raises(Seatsio::Exception::SeatsioException) { client.post("x") }
      assert_true(e.outcome_is_unknown?)
    end
  end
end
