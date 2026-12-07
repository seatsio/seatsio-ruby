require 'test_helper'
require 'util'
require 'seatsio/domain'

class CreateSeasonTest < SeatsioTestClient
  def test_chart_key_is_required
    chart_key = create_test_chart

    season = @seatsio.seasons.create chart_key: chart_key

    assert_not_equal(0, season.id)
    assert_not_nil(season.key)
    assert_true(season.is_top_level_season)
    assert_nil(season.top_level_season_key)
    assert_equal([], season.partial_season_keys)
    assert_equal([], season.events)
    assert_equal(chart_key, season.chart_key)
    assert_equal(season.table_booking_config.mode, 'INHERIT')
    assert_nil(season.for_sale_config)
    assert_nil(season.updated_on)
  end

  def test_key_is_optional
    chart = @seatsio.charts.create

    season = @seatsio.seasons.create chart_key: chart.key, key: 'aSeason'

    assert_equal('aSeason', season.key)
  end

  def test_name_is_optional
    chart = @seatsio.charts.create

    season = @seatsio.seasons.create chart_key: chart.key, name: 'aSeason'

    assert_equal('aSeason', season.name)
  end

  def test_number_of_events_is_optional
    chart = @seatsio.charts.create

    season = @seatsio.seasons.create chart_key: chart.key, number_of_events: 2

    assert_equal(2, season.events.length)
  end

  def test_event_keys_is_optional
    chart = @seatsio.charts.create

    season = @seatsio.seasons.create chart_key: chart.key, event_keys: ['event1', 'event2']

    assert_equal(['event1', 'event2'], season.events.map { |e| e.key })
  end

  def test_table_booking_config_can_be_passed_in
    chart_key = create_test_chart_with_tables
    table_booking_config = Seatsio::TableBookingConfig::custom({ 'T1' => 'BY_TABLE', 'T2' => 'BY_SEAT' })

    season = @seatsio.seasons.create chart_key: chart_key, table_booking_config: table_booking_config

    assert_equal(table_booking_config.mode, season.table_booking_config.mode)
    assert_equal(table_booking_config.tables, season.table_booking_config.tables)
  end

  def test_channels_can_be_passed_in
    chart_key = create_test_chart
    season = @seatsio.seasons.create chart_key: chart_key, channels: [
      { key: "channelKey1", name: "channel 1", color: "#FF0000", index: 1, objects: %w[A-1 A-2] },
      { key: "channelKey2", name: "channel 2", color: "#0000FF", index: 2, objects: [] }
    ]

    expected_channels = [
      Seatsio::Channel.new("channelKey1", season.channels[0].id, "channel 1", "#FF0000", 1, %w[A-1 A-2], {}),
      Seatsio::Channel.new("channelKey2", season.channels[1].id, "channel 2", "#0000FF", 2, [], {})
    ]
    assert_equal(expected_channels, season.channels)
  end

  def test_for_sale_config_can_be_passed_in
    chart_key = create_test_chart
    for_sale_config = Seatsio::ForSaleConfig.new(false, ["A-1"], {"GA1" => 3}, ["Cat1"])

    season = @seatsio.seasons.create chart_key: chart_key, for_sale_config: for_sale_config, event_keys: ['event1']

    assert_equal(for_sale_config, season.for_sale_config)
    assert_equal(for_sale_config, @seatsio.events.retrieve(key: 'event1').season.for_sale_config)
  end

  def test_object_categories_can_be_passed_in
    chart_key = create_test_chart

    season = @seatsio.seasons.create chart_key: chart_key, object_categories: { 'A-1' => 10 }

    assert_equal({ 'A-1' => 10 }, season.object_categories)
  end

  def test_categories_can_be_passed_in
    chart_key = create_test_chart

    season = @seatsio.seasons.create chart_key: chart_key, categories: [Seatsio::Category.new('eventCat1', 'event level category', '#AAABBB')]

    assert_equal(TEST_CHART_CATEGORIES.size + 1, season.categories.size)
    assert_equal(TEST_CHART_CATEGORIES[0], season.categories[0])
    assert_equal(TEST_CHART_CATEGORIES[1], season.categories[1])
    assert_equal(TEST_CHART_CATEGORIES[2], season.categories[2])
    assert_equal(Seatsio::Category.new('eventCat1', 'event level category', '#AAABBB'), season.categories[3])
  end

  def test_for_sale_propagated_can_be_passed_in
    chart_key = create_test_chart

    season = @seatsio.seasons.create chart_key: chart_key, for_sale_propagated: false

    assert_false(season.for_sale_propagated)
  end

  def test_price_modifiers_can_be_passed_in
    chart_key = create_test_chart

    season = @seatsio.seasons.create chart_key: chart_key,
                                     price_modifiers: [Seatsio::PriceModifier.new('aisle', 'Aisle', '#00AAFF')],
                                     object_price_modifiers: { 'A-1' => 'aisle' }

    assert_equal([Seatsio::PriceModifier.new('aisle', 'Aisle', '#00AAFF')], season.price_modifiers)
    assert_equal({ 'A-1' => 'aisle' }, season.object_price_modifiers)
  end
end
