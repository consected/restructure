# frozen_string_literal: true

# Specs for recording delayed_job worker processes in the database: registration,
# heartbeats, unregistering, which workers count as live, and never raising into a worker.
require 'rails_helper'

RSpec.describe DelayedJobProcesses do
  include ActiveSupport::Testing::TimeHelpers

  let(:worker) do
    { worker_id: 'host-a:100', hostname: 'host-a', pid: 100, queues: ['default'], started_at: Time.current }
  end

  before { described_class.live_window = 1.minute }

  after { described_class.live_window = nil }

  it 'lists a registered worker with its hostname, pid and queues' do
    described_class.register(**worker)

    expect(described_class.count).to eq(1)
    expect(described_class.live_workers.first).to include('worker_id' => 'host-a:100', 'hostname' => 'host-a',
                                                          'pid' => 100, 'queues' => ['default'])
  end

  it 'keeps one row when the same worker registers again' do
    described_class.register(**worker)
    described_class.register(**worker)

    expect(DelayedJobProcess.where(worker_id: 'host-a:100').count).to eq(1)
  end

  it 'keeps a worker live while its heartbeats fall inside the live window' do
    described_class.register(**worker)

    travel 50.seconds
    described_class.heartbeat(**worker)
    travel 50.seconds

    expect(described_class.count).to eq(1)
  end

  it 'drops a worker whose heartbeats have stopped' do
    described_class.register(**worker)

    travel 2.minutes

    expect(described_class.count).to eq(0)
    expect(described_class.live_workers).to be_empty
  end

  it 'restores a worker row when a heartbeat finds it missing' do
    described_class.heartbeat(**worker)

    expect(described_class.count).to eq(1)
  end

  it 'removes a worker when it unregisters' do
    described_class.register(**worker)

    described_class.unregister(worker_id: 'host-a:100')

    expect(described_class.count).to eq(0)
  end

  it 'deletes stale rows when another worker registers' do
    described_class.register(**worker)
    travel 2.minutes
    described_class.register(**worker, worker_id: 'host-b:200', hostname: 'host-b', pid: 200)

    expect(DelayedJobProcess.where(worker_id: 'host-a:100')).to be_empty
  end

  it 'does not raise when the database write fails, so a worker keeps processing jobs' do
    allow(DelayedJobProcess).to receive(:upsert).and_raise(ActiveRecord::StatementInvalid, 'boom')

    expect { described_class.register(**worker) }.not_to raise_error
  end
end
