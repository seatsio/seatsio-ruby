require 'test_helper'
require 'util'
require 'support/fake_server'

class IdempotencyTest < SeatsioTestClient
  def create_event(body, key)
    RestClient::Request.execute(
      method: :post,
      url: "#{BASE_URL}/events",
      user: @user['secretKey'],
      payload: body.to_json,
      headers: { content_type: :json, 'Idempotency-Key' => key }
    )
  rescue RestClient::ExceptionWithResponse => e
    e.response
  end

  def test_the_same_key_replays_the_response
    use_company_with_idempotency_enabled
    chart_key = create_test_chart
    key = SecureRandom.uuid

    first = create_event({ chartKey: chart_key }, key)
    second = create_event({ chartKey: chart_key }, key)

    assert_equal(JSON.parse(first)['id'], JSON.parse(second)['id'])
    assert_equal('executed', first.headers[:idempotency_key_status])
    assert_equal('replayed', second.headers[:idempotency_key_status])
  end

  def test_the_same_key_with_a_different_request_is_rejected
    use_company_with_idempotency_enabled
    chart_key = create_test_chart
    key = SecureRandom.uuid
    create_event({ chartKey: chart_key }, key)

    response = create_event({ chartKey: chart_key, eventKey: 'anotherEvent' }, key)

    assert_equal('IDEMPOTENCY_KEY_REUSED', JSON.parse(response)['errors'][0]['code'])
  end

  def test_the_key_is_ignored_when_idempotency_is_not_enabled_for_the_company
    chart_key = create_test_chart
    key = SecureRandom.uuid

    first = create_event({ chartKey: chart_key }, key)
    second = create_event({ chartKey: chart_key }, key)

    refute_equal(JSON.parse(first)['id'], JSON.parse(second)['id'])
    assert_equal('ignored', first.headers[:idempotency_key_status])
  end

  def test_the_key_is_available_on_a_failed_request
    use_company_with_idempotency_enabled

    e = assert_raises(Seatsio::Exception::NotFoundException) { @seatsio.events.create(chart_key: 'unknownChart') }

    assert_match(/\A\h{8}-\h{4}-4\h{3}-[89ab]\h{3}-\h{12}\z/, e.idempotency_key)
    assert_false(e.outcome_is_unknown?)
  end

  { 'enabled' => true, 'not_enabled' => false }.each do |name, idempotency_enabled|
    define_method("test_a_lost_response_with_idempotency_#{name}_is_not_retried_and_has_an_unknown_outcome") do
      use_company_with_idempotency_enabled if idempotency_enabled
      chart_key = create_test_chart
      proxy = FakeServer.new
      begin
        proxy.enqueue(FakeResponses.forward_to(BASE_URL, drop_response: true))
        client_via_proxy = Seatsio::Client.new(Seatsio::Region.new(proxy.url), @user['secretKey'])

        e = assert_raises(Seatsio::Exception::SeatsioException) { client_via_proxy.events.create(chart_key: chart_key) }

        assert_true(e.outcome_is_unknown?)
        assert_equal(1, proxy.requests.length)
        assert_equal(1, @seatsio.events.list.to_a.length)
      ensure
        proxy.close
      end
    end
  end

  def test_a_write_that_ran_but_got_a_5xx_is_retried_with_the_same_key_and_runs_once
    use_company_with_idempotency_enabled
    chart_key = create_test_chart
    proxy = FakeServer.new
    begin
      proxy.enqueue(FakeResponses.forward_to(BASE_URL, respond_with: 500))
      proxy.enqueue(FakeResponses.forward_to(BASE_URL))
      client_via_proxy = Seatsio::Client.new(Seatsio::Region.new(proxy.url), @user['secretKey'])

      event = client_via_proxy.events.create(chart_key: chart_key)

      keys = proxy.requests.map { |request| request.header('Idempotency-Key') }
      assert_equal(2, keys.length)
      assert_equal(keys[0], keys[1])
      assert_equal([event.id], @seatsio.events.list.to_a.map(&:id))
    ensure
      proxy.close
    end
  end

  def test_a_write_that_ran_but_got_a_5xx_is_not_retried_when_idempotency_is_not_enabled
    chart_key = create_test_chart
    proxy = FakeServer.new
    begin
      proxy.enqueue(FakeResponses.forward_to(BASE_URL, respond_with: 500))
      client_via_proxy = Seatsio::Client.new(Seatsio::Region.new(proxy.url), @user['secretKey'])

      e = assert_raises(Seatsio::Exception::SeatsioException) { client_via_proxy.events.create(chart_key: chart_key) }

      assert_true(e.outcome_is_unknown?)
      assert_equal(1, proxy.requests.length)
      assert_equal(1, @seatsio.events.list.to_a.length)
    ensure
      proxy.close
    end
  end
end
