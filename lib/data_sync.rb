require 'fileutils'
require 'json'
require 'net/http'
require 'uri'

class DataSync
  class Error < StandardError; end

  ACCEPT = [
    'application/vnd.docker.distribution.manifest.list.v2+json',
    'application/vnd.docker.distribution.manifest.v2+json',
    'application/vnd.oci.image.index.v1+json',
    'application/vnd.oci.image.manifest.v1+json'
  ].join(',').freeze
  DOWNLOAD = '.download'.freeze
  INDEX_TYPES = ['application/vnd.docker.distribution.manifest.list.v2+json', 'application/vnd.oci.image.index.v1+json'].freeze
  MARKER = '.grid-data-digest'.freeze
  MAX_REDIRECTS = 5
  REFERENCE = %r{\A(?<registry>[^/]+)/(?<repository>[^:@]+)(?::(?<tag>[^@]+))?(?:@(?<digest>.+))?\z}

  attr_reader :directory, :image, :token

  def initialize(directory:, image:, token: nil)
    @directory = directory.to_s
    @image = image
    @token = token
    @parts = REFERENCE.match(image) || raise(ArgumentError, "Unknown image reference '#{image}'")
  end

  def call
    raise(Error, "#{directory} is not a mounted volume") unless volume?

    @authorization = nil
    manifest, digest = resolve
    return false if installed == digest

    manifest.fetch('layers').each { install(it.fetch('digest')) }
    File.write(marker, digest)
    true
  ensure
    FileUtils.rm_rf(download_directory)
  end

  def installed = (File.read(marker).strip if File.exist?(marker))

  private

  def authorization
    @authorization ||= begin
      uri = URI("https://#{registry}/token?scope=repository:#{repository}:pull")
      headers = token.to_s.empty? ? {} : { 'Authorization' => "Basic #{["x:#{token}"].pack('m0')}" }
      { 'Authorization' => "Bearer #{get(uri, headers) { JSON.parse(it.body).fetch('token') }}" }
    end
  end

  def download_directory = File.join(directory, DOWNLOAD)

  def extract(layer)
    IO.popen(['tar', '-xzf', '-', '-C', download_directory], 'wb') do |tar|
      get(URI("https://#{registry}/v2/#{repository}/blobs/#{layer}"), authorization) { |response| response.read_body { tar.write(it) } }
    end
    raise(Error, "tar exited with #{Process.last_status&.exitstatus} for #{layer}") unless Process.last_status&.success?
  end

  def get(uri, headers, redirects = MAX_REDIRECTS, &)
    location = nil
    Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https') do |http|
      http.request(Net::HTTP::Get.new(uri, headers)) do |response|
        case response
        when Net::HTTPRedirection then location = URI.join(uri, response['location'])
        when Net::HTTPSuccess then return yield(response)
        else raise(Error, "GET #{uri.host}#{uri.path} returned #{response.code}")
        end
      end
    end
    raise(Error, "Too many redirects for #{uri.host}#{uri.path}") if redirects.zero?

    get(location, location.host == uri.host ? headers : {}, redirects - 1, &)
  end

  def install(layer)
    FileUtils.rm_rf(download_directory)
    FileUtils.mkdir_p(download_directory)
    extract(layer)
    data = File.join(download_directory, 'data')
    Dir.children(data).each { File.rename(File.join(data, it), File.join(directory, it)) } if File.directory?(data)
  end

  def manifest(reference)
    get(URI("https://#{registry}/v2/#{repository}/manifests/#{reference}"), authorization.merge('Accept' => ACCEPT)) do |response|
      [JSON.parse(response.body), response['docker-content-digest']]
    end
  end

  def marker = File.join(directory, MARKER)
  def reference = @parts[:digest] || @parts[:tag] || 'latest'
  def registry = @parts[:registry]
  def repository = @parts[:repository]

  def resolve
    document, digest = manifest(reference)
    return [document, digest] unless INDEX_TYPES.include?(document['mediaType'])

    entry = document.fetch('manifests').find { it.dig('platform', 'architecture') != 'unknown' }
    raise(Error, "#{image} has no image manifest") if entry.nil?

    [manifest(entry.fetch('digest')).first, digest]
  end

  def volume? = File.stat(directory).dev != File.stat(File.dirname(File.expand_path(directory))).dev
end
