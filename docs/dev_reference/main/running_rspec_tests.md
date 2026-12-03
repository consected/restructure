# Running **rspec** tests

Automated tests for the project use **rspec**. The have reasonable, but by no means complete, coverage of the project, and
in general some manual testing is recommended.

To make testing faster, and to facilitate some developer tasks, the following additional notes may assist.

## Before running test, setup the test machine

Some initial setup is expected by _rspec_ tests prior to being run, to ensure they have access to everything required.

First, setup the mount to the Filestore filesystem, which sets up appropriate bind mounts required to test group security
of the NFS storage.

    app-scripts/setup-dev-filestore.sh

By default, real AWS API calls are not made, instead calling mock versions for predictable results. Occasionally it may be desirable
to test against the real AWS API endpoints to ensure the integration remains operational. This can be done by setting the environment
variable

    export NO_AWS_MOCKS=true

If your tests should include real AWS API calls, and your AWS profile requires MFA, ensure your CLI has access with the
environment variables `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_SESSION_TOKEN` appropriately set. If no MFA
is required, just ensure `AWS_PROFILE` is set.

To skip an AWS authorization check at the start of testing:

    export IGNORE_MFA=true

## Creating a test database

By default, the scripts use sudo to connect to the database as the superuser **postgres**. It is preferrable
if you have a Postgres user with your OS username with the attributes:

- `CREATEDB`
- `CREATEROLE`

If you have this user, set this environment variable to avoid a "sudo" login:

```
export USE_PG_UNAME=$(whoami)
```

Use `USE_PG_HOST=localhost` for IP rather than socket connections.

Run the following script to create a test database using the current `db/structure.sql` schema script:

    app-scripts/create-test-db.sh 1

The argument **1** ensures only a single database is created. For setup of multiple test databases to
support parallel testing, described below, run without any arguments.

    app-scripts/create-test-db.sh

This will create a test database for every available processor or core on the test machine.

## Dump the database structure to a script

Since the current `db/structure.sql` is used to make new test databases,
you may find it useful to create an up to date version from your latest
development database before creating a test database.

The following will dump just the required schemas, rather than
everything in the development database, making subsequent creation faster.

    FPHS_POSTGRESQL_SCHEMA=ml_app,ref_data FPHS_LOAD_APP_TYPES=1 bundle exec rails db:schema:dump

**NOTE:** the `db/schema.rb` file is not used, and if it is present it does not
represent a complete database and should not be used.

## Dropping a test database

Although the majority of tests run within a transaction and clean up after the example has run, some setup is performed
outside of transactions. Specifically, database configurations and user data is created outside transactions so that
_rspec/system/_ tests can see the data in the separate Selenium processes. This can lead to the test database becoming
bloated and slowing down simple tests after repeated runs.

    app-scripts/drop-test-db.sh

This will drop test databases for all processors / cores on the machine.

It also cleans up the test `/var/tmp/` directory structures used by the Filestore functionality,
to avoid attempts to overwrite directories pointed to by the previous database.

## Migrations

The test database should run migrations automatically, although this appears to not always be reliable.

Migrations of the test database become harder when there are multiple test databases to maintain. For this reason it
is easier to drop and create multiple databases using the latest structure, rather than attempting to migrate each by
hand. For fast testing during development, when running a single _\_spec.rb_ file, migrating the main test database as
normal will suffice. Remember to drop and create all test databases when it comes to run a full coverage parallel test.

    RAILS_ENV=test FPHS_LOAD_APP_TYPES=1 bundle exec rake db:migrate

## Check for an existing RSpec run

Before starting another RSpec process, check for runs already using this workspace and database:

    app-scripts/check_rspec_processes.sh

The check matches processes in this workspace whose `TEST_ENV_SET` and `TEST_ENV_NUMBER` equal those of the current shell, so runs using a different `TEST_ENV_NUMBER` (a different test database) do not block it. The command exits with status 1 and lists the PID, working directory, `TEST_ENV_SET`, and `TEST_ENV_NUMBER` when a matching process is found. Do not start another run until that process has been investigated. A status of 0 means no matching RSpec process was found.

`app-scripts/headless_rspec.sh` and `app-scripts/not_headless_rspec.sh` run this check automatically and exit with status 1 without starting RSpec if a process is found. Call the check manually only before direct `rspec` calls.

## Running single test

Single tests can be run as usual with rspec:

    bundle exec rspec spec/path...

After the first run, use the following to skip additional setup that happens within the `rails_helper.rb`

    SKIP_APP_SETUP=true SKIP_BROWSER_SETUP=true bundle exec rspec spec/path...

This will skip app, db and virtual display browser (for `spec/system`) setup, assuming they are already in place.
It is not recommended to use these environment variables when starting parallel tests.

## Running parallel tests

The **parallel** test gem is used to speed up testing considerably. First drop and create test databases for all cores,
then run:

    app-scripts/parallel_test.sh

This will run a subset of the full test suite on each processor / core of the machine.

To view failing tests, in a separate console run:

     less tmp/failing_specs.log

This log file is cleared shortly after running `parallel_test.sh`.

If any of the specs fail, they will be re-run in a single `rspec` (non-parallel) process. The results of this may be found at the end of the `tmp/failing_specs.log` file, or separately in the file `tmp/retest_output.log`

**NOTE**: the **brakeman** static tester is run at the start of a parallel test, to ensure testing is not being run against
dangerous code. To skip the _brakeman_ test, run instead:

    app-scripts/parallel_test.sh --no-brakeman

A subset of the full test suite can be run by specifying a path as the first argument. For example, the following will just
run the redcap model specs.

    app-scripts/parallel_test.sh --no-brakeman spec/models/redcap

Other useful options may be found by running

    app-scripts/parallel_test.sh --help

## Running Javascript tests with Jasmine

[jasmine-browser-runner](https://github.com/jasmine/jasmine-browser-runner) is used for Spec style Javascript testing. To simplify
running of the tests, use:

    app-scripts/jasmine-serve.sh

After a few seconds this will open a Firefox window with the test results. Firefox is used, since it doesn't enforce a security feature
that blocks debugging of Jasmine in the browser debugger (either by placing a breakpoint or using the `debugger;` instruction in the code.)

For automated testing, instead use:

    app-scripts/jasmine-serve.sh headless

This should run the tests, closing the browser window after use.

## Testing email functionality

To test IMAP functionality against a test server:

    docker pull greenmail/standalone:2.0.1
    docker run -t -i -p 3025:3025 -p 3110:3110 -p 3143:3143 -p 3465:3465 -p 3993:3993 -p 3995:3995 -p 8080:8080 greenmail/standalone:2.0.1

This server can also be used to test SMTP requests against a local server, without risk that any emails will actually be sent. The Rspec test suite doesn't currently use this, but may be extended to do so in the future.
