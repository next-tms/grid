require 'rails_helper'
require 'rubygems/package'

RSpec.describe(DataSync) do
  subject(:data_sync) { described_class.new(directory:, image: 'ghcr.io/next-tms/grid-data:8cd9f35f59b2', token:) }

  let(:blob) { 'https://pkg-containers.githubusercontent.com/ghcr1/blobs/sha256:layer' }
  let(:directory) { Dir.mktmpdir }
  let(:registry) { 'https://ghcr.io/v2/next-tms/grid-data' }
  let(:token) { nil }

  let(:layer) do
    tar = StringIO.new
    Gem::Package::TarWriter.new(tar) { |writer| writer.add_file_simple('data/overture.sqlite3', 0o644, 6) { it.write('places') } }
    gzip = StringIO.new
    Zlib::GzipWriter.wrap(gzip) { it.write(tar.string) }
    gzip.string
  end

  let(:index) do
    {
      manifests: [
        { digest: 'sha256:amd64', platform: { architecture: 'amd64', os: 'linux' } },
        { digest: 'sha256:attestation', platform: { architecture: 'unknown', os: 'unknown' } }
      ],
      mediaType: 'application/vnd.oci.image.index.v1+json'
    }
  end

  before do
    stub_request(:get, 'https://ghcr.io/token?scope=repository:next-tms/grid-data:pull').to_return(body: { token: 'bearer' }.to_json)
    stub_request(:get, "#{registry}/manifests/8cd9f35f59b2").to_return(
      body: index.to_json,
      headers: { 'Docker-Content-Digest' => 'sha256:index' }
    )
    stub_request(:get, "#{registry}/manifests/sha256:amd64").to_return(body: { layers: [{ digest: 'sha256:layer' }] }.to_json)
    stub_request(:get, "#{registry}/blobs/sha256:layer").to_return(headers: { 'Location' => blob }, status: 307)
    stub_request(:get, blob).to_return(body: layer)
    allow(File).to(receive(:stat).and_call_original)
    allow(File).to(receive(:stat).with(directory).and_return(instance_double(File::Stat, dev: 2)))
  end

  after { FileUtils.rm_rf(directory) }

  describe '#call' do
    it { expect(data_sync.call).to(be(true)) }

    it do
      data_sync.call
      expect(File.read(File.join(directory, 'overture.sqlite3'))).to(eq('places'))
    end

    it do
      data_sync.call
      expect(data_sync.installed).to(eq('sha256:index'))
    end

    it do
      data_sync.call
      expect(Dir.children(directory)).to(contain_exactly('.grid-data-digest', 'overture.sqlite3'))
    end

    it do
      data_sync.call
      expect(a_request(:get, "#{registry}/manifests/sha256:amd64").with(headers: { 'Authorization' => 'Bearer bearer' })).to(have_been_made)
    end

    it do
      data_sync.call
      expect(a_request(:get, blob).with { it.headers['Authorization'].nil? }).to(have_been_made)
    end

    context 'with the image installed' do
      before { File.write(File.join(directory, '.grid-data-digest'), 'sha256:index') }

      it { expect(data_sync.call).to(be(false)) }

      it do
        data_sync.call
        expect(a_request(:get, blob)).not_to(have_been_made)
      end
    end

    context 'with a token' do
      let(:token) { 'secret' }

      it do
        data_sync.call
        expect(a_request(:get, %r{\Ahttps://ghcr.io/token}).with(basic_auth: ['x', 'secret'])).to(have_been_made)
      end
    end

    context 'without a volume' do
      before { allow(File).to(receive(:stat).with(directory).and_call_original) }

      it { expect { data_sync.call }.to(raise_error(DataSync::Error, /is not a mounted volume/)) }

      it do
        expect { data_sync.call }.to(raise_error(DataSync::Error))
        expect(a_request(:get, blob)).not_to(have_been_made)
      end
    end

    context 'with a missing image' do
      before { stub_request(:get, "#{registry}/manifests/8cd9f35f59b2").to_return(status: 404) }

      it { expect { data_sync.call }.to(raise_error(DataSync::Error, /returned 404/)) }
    end

    context 'with a broken layer' do
      before { stub_request(:get, blob).to_return(body: 'broken') }

      it { expect { data_sync.call }.to(raise_error(DataSync::Error, /tar exited/)) }

      it do
        expect { data_sync.call }.to(raise_error(DataSync::Error))
        expect(Dir.children(directory)).to(be_empty)
      end
    end
  end
end
