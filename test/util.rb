require "rest-client"
require "json"
require 'seatsio/exception'

BASE_URL = (ENV["API_URL"] || "http://localhost:9001")
HTTPBIN_URL = (ENV["HTTPBIN_URL"] || "https://httpbingo.org")
USAGE_REPORTING_TESTS_API_URL = ENV["USAGE_REPORTING_TESTS_API_URL"]
USAGE_REPORTING_TESTS_SECRET_KEY = ENV["USAGE_REPORTING_TESTS_SECRET_KEY"]

TEST_CHART_CATEGORIES = [
  Seatsio::Category.new(9, 'Cat1', '#87A9CD', false),
  Seatsio::Category.new(10, 'Cat2', '#5E42ED', false),
  Seatsio::Category.new('string11', 'Cat3', '#5E42BB', false)
]

def test_client(secretKey, workspaceKey)
  Seatsio::Client.new(Seatsio::Region.new(BASE_URL), secretKey, workspaceKey)
end

def usage_reporting_client
  Seatsio::Client.new(Seatsio::Region.new(USAGE_REPORTING_TESTS_API_URL), USAGE_REPORTING_TESTS_SECRET_KEY, nil)
end

def usage_reporting_tests_configured?
  !blank?(USAGE_REPORTING_TESTS_API_URL) && !blank?(USAGE_REPORTING_TESTS_SECRET_KEY)
end

def blank?(value)
  value.nil? || value.strip.empty?
end

def create_test_user(settings = {})
  begin
    post = RestClient::Request.execute(
      method: :post,
      url: "#{BASE_URL}/system/private/create-test-company",
      user: system_api_secret,
      payload: settings.to_json,
      headers: { content_type: :json }
    )
    JSON.parse(post)
  rescue Exception => e
    raise Seatsio::Exception::SeatsioException.new("Failed to create a test company because " + e.message)
  end
end

def system_api_secret
  ENV["CORE_V2_API_SECRET"] || "superSecretSystemApi"
end

def create_test_chart_from_file(file)
  chart_file = File.read(Dir.pwd + "/test/#{file}")
  chart_key = SecureRandom.uuid

  url = "#{BASE_URL}/system/public/charts/#{chart_key}"
  post = RestClient::Request.execute method: :post, url: url, user: @user["secretKey"], payload: chart_file
  if post.is_a?(RestClient::Response)
    chart_key
  else
    raise "Failed to create a chart from file test/sampleChart.json"
  end
end

def create_test_chart
  create_test_chart_from_file('sampleChart.json')
end

def create_test_chart_with_sections
  create_test_chart_from_file('sampleChartWithSections.json')
end

def create_test_chart_with_floors
  create_test_chart_from_file('sampleChartWithFloors.json')
end

def create_test_chart_with_zones
  create_test_chart_from_file('sampleChartWithZones.json')
end

def create_test_chart_with_tables
  create_test_chart_from_file('sampleChartWithTables.json')
end

def create_test_chart_with_errors
  create_test_chart_from_file('sampleChartWithErrors.json')
end
