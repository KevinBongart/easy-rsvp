# Review instructions

What to check in a change to Easy RSVP beyond correctness, because no automated
check can see it. `AGENTS.md` has the project's rules.

## Always check: does this already exist?

For every method, constant, rule, query, parser or view fragment the change
adds, search before judging:

1. **Here.** Search `app/`, `lib/` and `config/` for the concept, not the
   wording: the domain words, the constants and fields it reads, the methods
   that return the same thing. Two places that would both have to change when
   the rule changes are a duplicate, however differently they are written.
2. **In Rails or Ruby.** Active Support, view helpers, the standard library.
3. **In a gem in `Gemfile.lock`.** Including one that only another gem pulled
   in.

A finding names both places as `file:line`, or the Rails or gem method to use.
Without that, do not report it. Two short pieces of code that look alike but
follow different rules are not a duplicate.

## Always check: did oversized code grow?

`.rubocop.yml` caps a class or module at 150 lines and a method at 20, without
blank lines and comments. Migrations have no method limit. `.rubocop_todo.yml` exempts the files that were over a
limit when the limits were added, each from the cop it failed, and RuboCop no
longer measures them for that. These are findings:

- An exempted class or module that ends up longer than before the change, or an
  exempted file where a method over 20 lines got longer or a new one appeared.
  Give the line counts before and after.
- A new entry in `.rubocop_todo.yml`, a raised limit, or a `rubocop:disable`
  for a size cop.
- An entry left in `.rubocop_todo.yml` for a file the change brought within the
  limit.
- A limit met by cutting a class or method at an arbitrary line instead of
  moving a responsibility out.

## Severity

- **Important:** a business rule that now lives in two places; oversized
  code that grew, or a new exemption from a size limit.
- **Nit:** every other finding from this file. At most five per review.

## Do not report

- Anything `bin/ci` already fails on, such as style, unused code, or code over a
  size limit in a file that is not exempt.
- Duplication between specs, where repeating a setup or an expected value is
  often clearer.
- Lockfiles and `db/schema.rb`.
- Duplication that was there before and that the change does not touch.
