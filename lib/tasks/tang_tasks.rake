# desc "Explaining what the task does"
# task :tang do
#   # Task goes here
# end

task :rails_best_practices do
  path = File.expand_path('../../../', __FILE__)
  sh "rails_best_practices #{path}"
end

task :brakeman do
  sh 'brakeman -q -z'
end

task :check do
  Rake::Task['spec'].invoke
  Rake::Task['cucumber'].invoke
  Rake::Task['brakeman'].invoke
  Rake::Task['rails_best_practices'].invoke
end

namespace :tang do
  task import_stripe: :environment do
    Tang::ImportStripeJob.perform_now
  end

  desc 'Email each customer whose card will have expired by their next charge. DRY_RUN=1 sends and records nothing'
  task notify_expiring_cards: :environment do
    dry_run = ENV['DRY_RUN'].present? && !%w[0 false].include?(ENV['DRY_RUN'].downcase)
    report = Tang::NotifyExpiringCards.call(dry_run: dry_run)
    puts report
    exit 1 if report.failed?
  end
end
