# Scout only instruments controllers when it monitors, which it never does in
# test. Install its controller instrumentation anyway, as production does, so
# specs run the order in which Scout and ActionController label a request.
ScoutApm::Instruments::ActionControllerRails3Rails4.new(ScoutApm::Agent.instance.context).install(prepend: false)
