require 'test_helper'
require 'util'

class RetrieveEventObjectInfoTest < SeatsioTestClient
  def test_retrieve_object_info
    chart_key = create_test_chart
    event = @seatsio.events.create chart_key: chart_key

    object_info = @seatsio.events.retrieve_object_info key: event.key, label: 'A-1'
    assert_equal(Seatsio::EventObjectInfo::FREE, object_info.status)
    assert_true(object_info.for_sale)
  end

  def test_price_modifier
    chart_key = create_test_chart
    event = @seatsio.events.create chart_key: chart_key,
                                   price_modifiers: [Seatsio::PriceModifier.new('aisle', 'Aisle', '#00AAFF')],
                                   object_price_modifiers: { 'A-1' => 'aisle' }

    object_infos = @seatsio.events.retrieve_object_infos key: event.key, labels: ['A-1', 'A-2']

    assert_equal('aisle', object_infos['A-1'].price_modifier_key)
    assert_equal('Aisle', object_infos['A-1'].price_modifier_name)
    assert_nil(object_infos['A-2'].price_modifier_key)
    assert_nil(object_infos['A-2'].price_modifier_name)
  end
end
