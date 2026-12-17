# frozen_string_literal: true

# These specs verify worker registration, heartbeat freshness, removal, counting,
# best-effort pruning, worker metadata, and graceful degradation on cache errors.

require 'rails_helper'

RSpec.describe DelayedJobProcesses, type: :model do
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }
  let(:storage) do
    described_class::MemcachedStore.new(
      cache: cache,
      live_window: 10.seconds,
      clock: -> { @now }
    )
  end
  let(:worker) do
    {
      worker_id: 'worker-one',
      hostname: 'worker-host',
      pid: 1234,
      queues: %w[default urgent],
      started_at: @now
    }
  end

  before do
    @now = Time.zone.parse('2026-01-01 12:00:00')
    described_class.store = storage
  end
  after { described_class.reset_store! }

  it 'returns a worker after registration' do
    described_class.register(**worker)

    expect(described_class.live_workers).to contain_exactly(
      a_hash_including(
        'worker_id' => 'worker-one',
        'hostname' => 'worker-host',
        'pid' => 1234,
        'queues' => %w[default urgent],
        'started_at' => @now,
        'last_heartbeat_at' => @now
      )
    )
  end

  it 'updates last-seen time when a worker heartbeats' do
    described_class.register(**worker)
    @now += 3.seconds

    described_class.heartbeat(worker_id: worker[:worker_id])

    expect(described_class.live_workers.first['last_heartbeat_at']).to eq(@now)
    expect(described_class.live_workers.first['started_at']).to eq(worker[:started_at])
  end

  it 'excludes workers whose last heartbeat is outside the live window' do
    described_class.register(**worker)
    @now += 11.seconds

    expect(described_class.live_workers).to be_empty
    expect(described_class.count).to eq(0)
  end

  it 'removes a worker when it unregisters' do
    described_class.register(**worker)

    described_class.unregister(worker_id: worker[:worker_id])

    expect(described_class.live_workers).to be_empty
  end

  it 'counts only registered live workers' do
    described_class.register(**worker)
    described_class.register(**worker, worker_id: 'worker-two', pid: 5678)

    expect(described_class.count).to eq(2)
  end

  it 'returns an empty list rather than raising when cache reads fail' do
    allow(cache).to receive(:read).and_raise(StandardError, 'cache unavailable')

    expect(described_class.live_workers).to eq([])
  end

  it 'returns live workers and counts them when pruning cannot acquire the index lock' do
    described_class.register(**worker, worker_id: 'expired-worker', pid: 5678)
    described_class.register(**worker)
    @now += 11.seconds
    storage.heartbeat(worker_id: worker[:worker_id])
    cache.write(storage.class::INDEX_LOCK_KEY, 'held')
    stub_const('DelayedJobProcesses::MemcachedStore::INDEX_LOCK_TIMEOUT', 0.seconds)

    aggregate_failures do
      expect(described_class.live_workers.pluck('worker_id')).to eq(['worker-one'])
      expect(described_class.count).to eq(1)
    end
  end

  it 'prunes expired worker IDs while registering a worker' do
    described_class.register(**worker)
    @now += 11.seconds

    described_class.register(**worker, worker_id: 'worker-two', pid: 5678)

    expect(cache.read(storage.class::INDEX_KEY)).to eq(['worker-two'])
  end

  it 'returns the expected worker attribute keys' do
    allow(Socket).to receive(:gethostname).and_return('worker-host')
    allow(Delayed::Worker).to receive(:queues).and_return(%w[default urgent])

    expect(described_class.current_worker_attributes.keys).to contain_exactly(
      :worker_id,
      :hostname,
      :pid,
      :queues,
      :started_at
    )
  end
end
