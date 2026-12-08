/// The server this build talks to.
///
/// Both values come from --dart-define and deliberately have no defaults: a
/// build that forgets one must not exist, because a silent fallback would point
/// at the wrong project. The const guard below makes that a compile error.
///
/// This file is excluded from the analyzer in analysis_options.yaml on purpose:
/// the analyzer has no --dart-define, so it can never evaluate this const and
/// would report it as an error on every run. dart2js still evaluates it in the
/// build, which is where the guard has to bite.
const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
const supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');

class _EnvGuard {
  const _EnvGuard()
      : assert(supabaseUrl != '', 'SUPABASE_URL is not defined'),
        assert(supabaseAnonKey != '', 'SUPABASE_ANON_KEY is not defined');
}

/// Referenced from initServer so nothing can tree-shake the check away.
const envGuard = _EnvGuard();
