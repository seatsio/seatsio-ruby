require "socket"
require "openssl"
require "json"
require "rest-client"

class RecordedRequest
  attr_reader :method, :path, :headers, :body

  def initialize(method, path, headers, body)
    @method = method
    @path = path
    @headers = headers
    @body = body
  end

  def header(name)
    @headers[name.downcase]
  end
end

module FakeResponses
  module_function

  def respond(status, body = "", headers = {})
    lambda do |conn, _request|
      all_headers = { "Content-Length" => body.bytesize.to_s, "Connection" => "close" }.merge(headers)
      head = "HTTP/1.1 #{status} Status\r\n" + all_headers.map { |name, value| "#{name}: #{value}\r\n" }.join
      conn.write(head + "\r\n" + body)
    end
  end

  def respond_json(status, body, headers = {})
    respond(status, JSON.generate(body), { "Content-Type" => "application/json" }.merge(headers))
  end

  def respond_error(status, code, headers = {})
    respond_json(status, { "errors" => [{ "code" => code, "message" => "error" }], "requestId" => "aRequestId" }, headers)
  end

  def executed_server_error(status = 500)
    respond(status, "", { "Idempotency-Key-Status" => "executed" })
  end

  def close_without_response
    lambda { |_conn, _request| }
  end

  def reset_connection
    lambda do |conn, _request|
      conn.setsockopt(Socket::SOL_SOCKET, Socket::SO_LINGER, [1, 0].pack("ii"))
    end
  end

  def truncated_body
    raw("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 100\r\nConnection: close\r\n\r\n{\"ok\"")
  end

  def undecodable_body
    respond(200, "this is not gzip", { "Content-Type" => "application/json", "Content-Encoding" => "gzip" })
  end

  def bad_status_line
    raw("this is not HTTP\r\n\r\n")
  end

  def hang(seconds)
    lambda { |_conn, _request| sleep(seconds) }
  end

  def stall_mid_body(seconds)
    lambda do |conn, _request|
      conn.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 20\r\nConnection: close\r\n\r\n{\"ok\"")
      sleep(seconds)
    end
  end

  def bad_tls_record
    lambda do |conn, _request|
      conn.to_io.write("\x17\x03\x03\x00\x20".b + Random.bytes(32))
    end
  end

  def raw(bytes)
    lambda { |conn, _request| conn.write(bytes) }
  end

  def forward_to(base_url, drop_response: false, respond_with: nil)
    lambda do |conn, request|
      headers = request.headers.reject { |name, _| ["host", "content-length", "accept-encoding"].include?(name) }
      response = begin
        RestClient::Request.execute(method: request.method.downcase.to_sym, url: base_url + request.path, headers: headers, payload: request.body)
      rescue RestClient::ExceptionWithResponse => e
        e.response
      end
      unless drop_response
        forwarded = {}
        forwarded["Content-Type"] = response.headers[:content_type] if response.headers[:content_type]
        forwarded["Idempotency-Key-Status"] = response.headers[:idempotency_key_status] if response.headers[:idempotency_key_status]
        respond(respond_with || response.code, response.body, forwarded).call(conn, request)
      end
    end
  end
end

module FakeTls
  module_function

  def trusted
    @trusted ||= generate
  end

  def untrusted
    @untrusted ||= generate
  end

  def generate
    key = OpenSSL::PKey::RSA.new(2048)
    certificate = OpenSSL::X509::Certificate.new
    certificate.version = 2
    certificate.serial = 1
    certificate.subject = OpenSSL::X509::Name.parse("/CN=127.0.0.1")
    certificate.issuer = certificate.subject
    certificate.public_key = key.public_key
    certificate.not_before = Time.now - 60
    certificate.not_after = Time.now + 3600
    extensions = OpenSSL::X509::ExtensionFactory.new
    extensions.subject_certificate = certificate
    extensions.issuer_certificate = certificate
    certificate.add_extension(extensions.create_extension("subjectAltName", "IP:127.0.0.1"))
    certificate.add_extension(extensions.create_extension("basicConstraints", "CA:TRUE", true))
    certificate.sign(key, OpenSSL::Digest.new("SHA256"))
    [certificate, key]
  end
end

module TrustTheTrustedFakeTlsCertificate
  def default_ssl_cert_store
    super.tap { |store| store.add_cert(FakeTls.trusted[0]) }
  end
end

RestClient::Request.singleton_class.prepend(TrustTheTrustedFakeTlsCertificate)

class FakeServer
  attr_reader :port, :requests, :unexpected_requests

  def initialize(port = 0, tls: nil)
    @requests = []
    @actions = []
    @unexpected_requests = 0
    @tls = tls
    @lock = Mutex.new
    @server = TCPServer.new("127.0.0.1", port)
    @port = @server.addr[1]
    @running = true
    @thread = Thread.new { serve }
  end

  def url
    "#{@tls ? 'https' : 'http'}://127.0.0.1:#{@port}"
  end

  def enqueue(action)
    @lock.synchronize { @actions << action }
  end

  def close
    @running = false
    @server.close
    @thread.join
  end

  private

  def serve
    while @running
      begin
        conn = @server.accept
      rescue IOError, Errno::EBADF
        break
      end
      Thread.new(conn) { |c| handle(c) }
    end
  end

  def handle(conn)
    conn = wrap_in_tls(conn) if @tls
    return if conn.nil?
    begin
      request = read_request(conn)
      return if request.nil?
      action = @lock.synchronize do
        @requests << request
        next_action = @actions.shift
        @unexpected_requests += 1 if next_action.nil?
        next_action
      end
      (action || FakeResponses.respond(599, "no response queued")).call(conn, request)
    rescue StandardError
      nil
    ensure
      conn.close rescue nil
    end
  end

  def wrap_in_tls(conn)
    certificate, key = @tls == :untrusted ? FakeTls.untrusted : FakeTls.trusted
    context = OpenSSL::SSL::SSLContext.new
    context.cert = certificate
    context.key = key
    tls = OpenSSL::SSL::SSLSocket.new(conn, context)
    tls.sync_close = true
    tls.accept
    tls
  rescue StandardError
    conn.close rescue nil
    nil
  end

  def read_request(conn)
    data = +""
    until data.include?("\r\n\r\n")
      chunk = conn.readpartial(4096) rescue nil
      return nil if chunk.nil?
      data << chunk
    end
    head, body = data.split("\r\n\r\n", 2)
    lines = head.split("\r\n")
    method, path, = lines[0].split(" ", 3)
    headers = lines[1..].to_h do |line|
      name, value = line.split(":", 2)
      [name.strip.downcase, value.strip]
    end
    length = headers.fetch("content-length", "0").to_i
    while body.bytesize < length
      chunk = conn.readpartial(4096) rescue nil
      break if chunk.nil?
      body << chunk
    end
    RecordedRequest.new(method, path, headers, body)
  end
end

class SilentServer
  attr_reader :url

  def initialize
    @server = TCPServer.new("127.0.0.1", 0)
    @url = "https://127.0.0.1:#{@server.addr[1]}"
  end

  def close
    @server.close
  end
end

def unused_port
  server = TCPServer.new("127.0.0.1", 0)
  port = server.addr[1]
  server.close
  port
end
