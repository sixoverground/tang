require 'rails_helper'
require 'rake'

describe 'rake tang:notify_expiring_cards' do
  let(:task) { Rake::Task['tang:notify_expiring_cards'] }

  before(:all) do
    Rake.application = Rake::Application.new
    Rake::Task.define_task(:environment)
    load Tang::Engine.root.join('lib/tasks/tang_tasks.rake').to_s
  end

  after(:all) { Rake.application = Rake::Application.new }

  after do
    task.reenable
    ENV.delete('DRY_RUN')
  end

  def report(emailed_ids: [], failures: {}, dry_run: false)
    Tang::NotifyExpiringCards::Report.new(dry_run: dry_run, considered: emailed_ids.size + failures.size,
                                          card_fine: 0, skipped: 0, emailed_ids: emailed_ids, failures: failures)
  end

  it 'runs the service for real and prints its report' do
    expect(Tang::NotifyExpiringCards).to receive(:call).with(dry_run: false).and_return(report(emailed_ids: [7]))

    expect { task.invoke }.to output(/Emailed: 1\n.*Emailed customers: 7/m).to_stdout
  end

  it 'honours DRY_RUN=1' do
    ENV['DRY_RUN'] = '1'
    expect(Tang::NotifyExpiringCards).to receive(:call).with(dry_run: true)
                                                       .and_return(report(emailed_ids: [7], dry_run: true))

    expect { task.invoke }.to output(/Would email customers: 7/).to_stdout
  end

  it 'exits non-zero when any customer failed' do
    allow(Tang::NotifyExpiringCards).to receive(:call)
      .and_return(report(failures: { 9 => 'Stripe::APIConnectionError' }))

    expect do
      expect { task.invoke }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
    end.to output(/Failed customers: 9 \(Stripe::APIConnectionError\)/).to_stdout
  end
end
