require 'seatsio/exception'
require 'seatsio/httpClient'
require 'seatsio/domain'
require 'json'
require 'cgi'

module Seatsio
  # Client for fetching event reports
  class EventReportsClient
    def initialize(http_client, season_bookings_propagated: true)
      @http_client = http_client
      @season_bookings_propagated = season_bookings_propagated
    end

    def with_season_bookings_not_propagated
      EventReportsClient.new(@http_client, season_bookings_propagated: false)
    end

    def by_status(event_key, status = nil)
      fetch_report('byStatus', event_key, status)
    end

    def summary_by_status(event_key)
      fetch_summary_report('byStatus', event_key)
    end

    def deep_summary_by_status(event_key)
      fetch_deep_summary_report('byStatus', event_key)
    end

    def by_object_type(event_key, object_type = nil)
      fetch_report('byObjectType', event_key, object_type)
    end

    def summary_by_object_type(event_key)
      fetch_summary_report('byObjectType', event_key)
    end

    def deep_summary_by_object_type(event_key)
      fetch_deep_summary_report('byObjectType', event_key)
    end

    def by_category_key(event_key, category_key = nil)
      fetch_report('byCategoryKey', event_key, category_key)
    end

    def summary_by_category_key(event_key)
      fetch_summary_report('byCategoryKey', event_key)
    end

    def deep_summary_by_category_key(event_key)
      fetch_deep_summary_report('byCategoryKey', event_key)
    end

    def by_category_label(event_key, category_label = nil)
      fetch_report('byCategoryLabel', event_key, category_label)
    end

    def summary_by_category_label(event_key)
      fetch_summary_report('byCategoryLabel', event_key)
    end

    def deep_summary_by_category_label(event_key)
      fetch_deep_summary_report('byCategoryLabel', event_key)
    end

    def by_price_modifier(event_key, price_modifier_key = nil)
      fetch_report('byPriceModifier', event_key, price_modifier_key)
    end

    def summary_by_price_modifier(event_key)
      fetch_summary_report('byPriceModifier', event_key)
    end

    def deep_summary_by_price_modifier(event_key)
      fetch_deep_summary_report('byPriceModifier', event_key)
    end

    def by_section(event_key, section = nil)
      fetch_report('bySection', event_key, section)
    end

    def summary_by_section(event_key)
      fetch_summary_report('bySection', event_key)
    end

    def deep_summary_by_section(event_key)
      fetch_deep_summary_report('bySection', event_key)
    end

    def by_zone(event_key, zone = nil)
      fetch_report('byZone', event_key, zone)
    end

    def summary_by_zone(event_key)
      fetch_summary_report('byZone', event_key)
    end

    def deep_summary_by_zone(event_key)
      fetch_deep_summary_report('byZone', event_key)
    end

    def by_availability(event_key, availability = nil)
      fetch_report('byAvailability', event_key, availability)
    end

    def summary_by_availability(event_key)
      fetch_summary_report('byAvailability', event_key)
    end

    def deep_summary_by_availability(event_key)
      fetch_deep_summary_report('byAvailability', event_key)
    end

    def by_availability_reason(event_key, availability_reason = nil)
      fetch_report('byAvailabilityReason', event_key, availability_reason)
    end

    def summary_by_availability_reason(event_key)
      fetch_summary_report('byAvailabilityReason', event_key)
    end

    def deep_summary_by_availability_reason(event_key)
      fetch_deep_summary_report('byAvailabilityReason', event_key)
    end

    def by_channel(event_key, channelKey = nil)
      fetch_report('byChannel', event_key, channelKey)
    end

    def summary_by_channel(event_key)
      fetch_summary_report('byChannel', event_key)
    end

    def deep_summary_by_channel(event_key)
      fetch_deep_summary_report('byChannel', event_key)
    end

    def by_label(event_key, label = nil)
      fetch_report('byLabel', event_key, label)
    end

    def by_order_id(event_key, order_id = nil)
      fetch_report('byOrderId', event_key, order_id)
    end

    def flat_list(event_key)
      url = "reports/events/#{event_key}"
      body = @http_client.get(url, query_params)
      body.map { |item| EventObjectInfo.new(item) }
    end

    def flat_list_csv(event_key)
      url = "reports/events/#{event_key}.csv"
      @http_client.get_raw(url, query_params)
    end

    private

    def fetch_summary_report(report_type, event_key)
      url = "reports/events/#{event_key}/#{report_type}/summary"
      @http_client.get(url, query_params)
    end

    def fetch_deep_summary_report(report_type, event_key)
      url = "reports/events/#{event_key}/#{report_type}/summary/deep"
      @http_client.get(url, query_params)
    end

    def fetch_report(report_type, event_key, report_filter = nil)
      if report_filter
        url = "reports/events/#{event_key}/#{report_type}/#{report_filter}"
        body = @http_client.get(url, query_params)
        EventReport.new(body[report_filter])
      else
        url = "reports/events/#{event_key}/#{report_type}"
        body = @http_client.get(url, query_params)
        EventReport.new(body)
      end
    end

    def query_params
      return {} if @season_bookings_propagated

      { 'seasonBookingsPropagated' => 'false' }
    end
  end
end
