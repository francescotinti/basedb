program TestRunner;

uses
  blaise.testing,
  blaise.testing.runner.text,
  basedb.values.tests,
  basedb.target.tests,
  basedb.params.tests,
  basedb.connection.tests,
  basedb.servers.tests;

begin
  Halt(RunAll());
end.
