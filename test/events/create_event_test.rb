require 'test_helper'
require 'util'
require 'seatsio/domain'
require 'seatsio/domain'

class CreateEventTest < SeatsioTestClient
  def test_chart_key_is_required
    chart_key = create_test_chart
    event = @seatsio.events.create chart_key: chart_key

    assert_operator(event.id, :!=, 0)
    assert_operator(event.key, :!=, nil)
    assert_equal(chart_key, event.chart_key)
    assert_equal(event.table_booking_config.mode, 'INHERIT')
    assert_nil(event.for_sale_config)
    assert_nil(event.updated_on)
    assert_equal(TEST_CHART_CATEGORIES, event.categories)

    # TODO: assert_that(event.created_on).is_between_now_minus_and_plus_minutes(datetime.utcnow(), 1)
  end

  def test_event_key_is_optional
    chart = @seatsio.charts.create

    event = @seatsio.events.create chart_key: chart.key, event_key: 'eventje'
    assert_equal('eventje', event.key)
  end

  def test_table_booking_config_custom_can_be_used
    chart_key = create_test_chart_with_tables
    table_booking_config = Seatsio::TableBookingConfig::custom({ 'T1' => 'BY_TABLE', 'T2' => 'BY_SEAT' })

    event = @seatsio.events.create chart_key: chart_key, table_booking_config: table_booking_config
    assert_operator(event.key, :!=, '')
    assert_equal(table_booking_config.mode, event.table_booking_config.mode)
    assert_equal(table_booking_config.tables, event.table_booking_config.tables)
  end

  def test_table_booking_config_inherit_can_be_used
    chart_key = create_test_chart_with_tables

    event = @seatsio.events.create chart_key: chart_key, table_booking_config: Seatsio::TableBookingConfig::inherit()
    assert_operator(event.key, :!=, '')
    assert_equal('INHERIT', event.table_booking_config.mode)
  end

  def test_object_categories
    chart_key = create_test_chart

    event = @seatsio.events.create chart_key: chart_key, object_categories: { 'A-1' => 10 }

    assert_equal({ 'A-1' => 10 }, event.object_categories)
  end

  def test_categories
    chart_key = create_test_chart

    event = @seatsio.events.create chart_key: chart_key, categories: [Seatsio::Category.new('eventCat1', 'event level category', '#AAABBB')]

    assert_equal(TEST_CHART_CATEGORIES.size + 1, event.categories.size)
    assert_equal(TEST_CHART_CATEGORIES[0], event.categories[0])
    assert_equal(TEST_CHART_CATEGORIES[1], event.categories[1])
    assert_equal(TEST_CHART_CATEGORIES[2], event.categories[2])
    assert_equal(Seatsio::Category.new('eventCat1', 'event level category', '#AAABBB'), event.categories[3])
  end

  def test_name
    chart = @seatsio.charts.create

    event = @seatsio.events.create chart_key: chart.key, name: 'My event'

    assert_equal('My event', event.name)
  end

  def test_date
    chart = @seatsio.charts.create

    event = @seatsio.events.create chart_key: chart.key, date: Date.iso8601('2022-01-05')

    assert_equal(Date.iso8601('2022-01-05'), event.date)
  end

  def test_channels
    chart_key = create_test_chart
    event = @seatsio.events.create chart_key: chart_key, channels: [
      { key: "channelKey1", name: "channel 1", color: "#FF0000", index: 1, objects: %w[A-1 A-2] },
      { key: "channelKey2", name: "channel 2", color: "#0000FF", index: 2, objects: [] }
    ]

    expected_channels = [
      Seatsio::Channel.new("channelKey1", event.channels[0].id, "channel 1", "#FF0000", 1, %w[A-1 A-2], {}),
      Seatsio::Channel.new("channelKey2", event.channels[1].id, "channel 2", "#0000FF", 2, [], {})
    ]
    assert_equal(expected_channels, event.channels)
  end

  def test_for_sale_config
    chart_key = create_test_chart
    for_sale_config = Seatsio::ForSaleConfig.new(false, ["A-1"], {"GA1" => 3}, ["Cat1"])

    event = @seatsio.events.create chart_key: chart_key, for_sale_config: for_sale_config

    assert_equal(for_sale_config, event.for_sale_config)
  end

  def test_price_modifiers
    chart_key = create_test_chart

    event = @seatsio.events.create chart_key: chart_key,
                                   price_modifiers: [Seatsio::PriceModifier.new('aisle', 'Aisle', '#00AAFF'), Seatsio::PriceModifier.new('gold', 'Gold')],
                                   object_price_modifiers: { 'A-1' => 'aisle', 'A-2' => 'gold' }

    assert_equal(2, event.price_modifiers.size)
    assert_equal(Seatsio::PriceModifier.new('aisle', 'Aisle', '#00AAFF'), event.price_modifiers[0])
    assert_equal('gold', event.price_modifiers[1].key)
    assert_equal('Gold', event.price_modifiers[1].name)
    assert_not_nil(event.price_modifiers[1].color)
    assert_equal({ 'A-1' => 'aisle', 'A-2' => 'gold' }, event.object_price_modifiers)
    assert_equal({ 'A-1' => 'aisle', 'A-2' => 'gold' }, event.own_object_price_modifiers)
  end

  def test_no_price_modifiers
    chart_key = create_test_chart

    event = @seatsio.events.create chart_key: chart_key

    assert_equal([], event.price_modifiers)
  end
end
