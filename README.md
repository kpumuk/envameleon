<a id="readme-top"></a>

<div align="center">
  <img src="assets/envameleon.png" alt="ENVameleon — Leave no ENVidence." width="800">

  <h1>ENVameleon</h1>
  <p><strong>Leave no ENVidence.</strong></p>
  <p>Hide the first process environment shown by Linux without changing Ruby's <code>ENV</code>.</p>
  <p>
    <a href="#about">About</a> ·
    <a href="#getting-started">Get started</a> ·
    <a href="#usage">Usage</a> ·
    <a href="#how-it-works">How it works</a> ·
    <a href="#development">Development</a>
  </p>
</div>

## Table of Contents

- [About](#about)
- [Getting Started](#getting-started)
- [Native Gems](#native-gems)
- [Usage](#usage)
- [How It Works](#how-it-works)
- [Process Inheritance](#process-inheritance)
- [Security Limits](#security-limits)
- [Development](#development)
- [License](#license)

## About

Linux exposes the environment passed at process start through
`/proc/self/environ`. ENVameleon lets a Ruby process mask, scrub, or drop that
view after boot. Ruby's live `ENV` stays intact.

### Why this matters

Suppose your app keeps its credentials in an encrypted file. Your container
runner passes the unlock key through the process environment. The encrypted
file may seem safe even if an attacker can read any file that the app can
access.

Guess again. Linux also exposes `/proc/self/environ` as a file. It may hold the
unlock key passed at process launch. An attacker who reads both files can
decrypt the credentials, recover a session signing key, and forge sessions.

ENVameleon removes this copy of the key from the proc view after app boot.

The gem has no runtime dependencies. Loading it does not change anything. Your
app chooses when to call one of its three methods.

## Getting Started

### Requirements

- CRuby 3.2 or newer
- Linux for changes to `/proc/self/environ`
- The Linux `CAP_SYS_RESOURCE` right only for `ENV.drop_proc_data`

On macOS and Windows, all three methods are safe no-ops.

### Installation

Install the gem:

```console
gem install envameleon
```

Or add it to your `Gemfile`:

```ruby
gem "envameleon"
```

Then load it:

```ruby
require "envameleon"
```

[Back to top](#readme-top).

## Native Gems

ENVameleon publishes precompiled native gems for its supported CRuby minors on:

- GNU/Linux and musl Linux on x86-64 and AArch64

The macOS and Windows gems contain the documented pure-Ruby no-ops. There is no
native code to compile on those systems. Linux is split into `-linux-gnu` and
`-linux-musl` gems so a glibc binary is never mistaken for a musl binary. These
multi-ABI gems require RubyGems 3.3.22 or newer; musl users should use Bundler
2.5.6 or newer.

RubyGems and Bundler 4.1 or newer prefer a content-addressed gem containing
only the binary for your Ruby minor. Older clients use the multi-ABI gem,
which bundles every supported Ruby minor for that platform. Neither format
needs a compiler. If there is no precompiled binary for your Ruby, the generic
source gem runs `extconf.rb` and requires a C compiler, Make, and the Ruby
headers. macOS and Windows continue to select their compiler-free no-op gems.
If neither a native nor source fallback applies on Linux, `require "envameleon"`
fails closed instead of silently exposing the process environment.

Every GitHub release includes the gems and `SHA256SUMS`. Release gems also have
GitHub build-provenance attestations, which can be checked with:

```console
gh attestation verify envameleon-0.5.0-x86_64-linux-gnu.gem --repo kpumuk/envameleon
```

[Back to top](#readme-top).

## Usage

```ruby
require "envameleon"

ENV.mask_proc_data
# SECRET=example becomes SECRET=e*****e in /proc/self/environ

ENV.scrub_proc_data
# /proc/self/environ now holds NUL bytes except for any LD_LIBRARY_PATH entry

ENV.drop_proc_data
# /proc/self/environ is now zero bytes long
```

| Method | Result in `/proc/self/environ` | File length | Permissions |
| --- | --- | --- | --- |
| `ENV.mask_proc_data` | Names plus the first and last value byte; `LD_LIBRARY_PATH` untouched | Unchanged | None |
| `ENV.scrub_proc_data` | NUL bytes except for `LD_LIBRARY_PATH` | Unchanged | None |
| `ENV.drop_proc_data` | Empty | Zero | `CAP_SYS_RESOURCE` |

Choose the least power you need.

> [!IMPORTANT]
> `ENV.drop_proc_data` requires `CAP_SYS_RESOURCE` on Linux. Without it, the
> method raises `Errno::EPERM`.

Masking works on raw bytes, not characters. For entries it masks, it replaces
all value bytes except the first and last with `*`. Values shorter than three
bytes stay unchanged.

Masking and scrubbing leave the original `LD_LIBRARY_PATH` entry visible on all
Linux systems because the musl dynamic linker still uses its original bytes to
find libraries. Changing or deleting the variable in Ruby's `ENV` does not
change the original entry. Dropping hides it without rewriting the bytes.

[Back to top](#readme-top).

## How It Works

CRuby moves its active environment during startup. Linux still keeps the old
range used by `/proc/self/environ`. ENVameleon reads that range from
`/proc/self/stat`.

Masking and scrubbing first check that Ruby no longer uses the old range. They
then change those bytes in place. If Ruby still uses any of them, the method
raises an error and changes nothing.

Dropping uses `PR_SET_MM_ENV_END` to move the end of the kernel's view to its
start. This makes `/proc/self/environ` truly zero-length. Linux requires the
`CAP_SYS_RESOURCE` right for that call.

## Process Inheritance

Call a method before `fork` and each child inherits the changed proc view.
`fork` copies the changed bytes and does not rebuild them from Ruby `ENV`. Ruby
`ENV` remains available in the parent and children. The test suite checks this
with a second fork for all three methods.

`spawn`, `system`, and `exec` are different. They give the new program a fresh
proc environment. That program must load ENVameleon and call a method itself.

### Forking servers

Call the method in the parent before it forks so workers inherit the changed
view. Scrubbing leaves `LD_LIBRARY_PATH` visible in both the parent and workers.

Do not rely on a worker boot hook alone. It changes only the worker. The parent
runs as the same user, so anyone who can read the worker's files can also read
`/proc/<parent pid>/environ`.

These examples use scrubbing, which needs no extra right. In the Unicorn, Puma,
and Karafka examples, a failed call stops the server before it starts work.

#### Unicorn

Call the method at the top of the Unicorn config file. The master evaluates it
before it forks workers.

```ruby
# config/unicorn.rb
require "envameleon"

ENV.scrub_proc_data
```

#### Puma

Call the method at the top of `config/puma.rb`. This works in single and
cluster mode.

```ruby
# config/puma.rb
require "envameleon"

ENV.scrub_proc_data
```

Puma logs and ignores errors raised in `before_worker_boot`. A failed call
there leaves the worker running with its environment visible.

#### Sidekiq

Standard Sidekiq uses threads. Its startup hook runs before work begins. Sidekiq
Enterprise Swarm runs the hook in each child. The swarm parent is a separate
process and keeps its own view. See [Security Limits](#security-limits).

```ruby
require "envameleon"

Sidekiq.configure_server do |config|
  config.on(:startup) { ENV.scrub_proc_data }
end
```

#### Karafka

Call the method at the top of `karafka.rb`. Both `karafka server` and the Swarm
supervisor load this file before they start work. Swarm nodes inherit the
changed view. The `app.running` event never runs in the Swarm supervisor.

```ruby
# karafka.rb
require "envameleon"

ENV.scrub_proc_data
```

If a child calls `ENV.drop_proc_data`, it must still have the needed Linux right.

[Back to top](#readme-top).

## Security Limits

> [!WARNING]
> **`CAP_SYS_RESOURCE` grants broad powers outside ENVameleon.**
>
> `ENV.drop_proc_data` needs this Linux capability. Grant it only if you accept
> its wider access. Masking and scrubbing do not need it.

ENVameleon changes only what `/proc/self/environ` shows. It does not erase every
copy of a secret. It gives no protection from memory disclosure, debuggers, or
core dumps.

ENVameleon changes only the process that calls it and the children it forks
later. Any other process started with the secret still shows it in
`/proc/<pid>/environ`. That includes the parent, PID 1 in a container, wrapper
shells, and process managers. A process running as the same user can usually
read those files. Start the app with `exec` so no wrapper shell stays behind.

Dropping leaves the old bytes in memory. Masking keeps variable names and the
outer bytes of masked values. Short values remain fully visible. Masking and
scrubbing both leave `LD_LIBRARY_PATH` visible in `/proc/self/environ` if it was
present at startup and has not already been overwritten.

Code that saved a pointer into the original environment before Ruby started,
such as the dynamic linker or a preloaded library, sees any bytes that masking
or scrubbing rewrites, even though Ruby's `ENV` stays unchanged. Neither method
can restore an entry that a long process title or other code has already
overwritten.

[Back to top](#readme-top).

## Development

Install the checksum-locked development bundle and run the `test/unit` suite.
The test task compiles the extension on Linux and exercises the pure-Ruby no-ops
elsewhere:

```console
bundle install
bundle exec rake test
bundle exec rake standard
```

On Linux, the drop test runs when `CAP_SYS_RESOURCE` is available. Otherwise,
that one test is omitted.

Build the macOS and Windows no-op gems and the Linux source fallback with:

```console
bundle exec rake gem
```

Native builds run in a container image pinned by digest for each platform.
The build checks the SHA-256 checksums of RubyGems 4.1.1 and the Bundler version
in `Gemfile.lock` before installing them. Bundler then checks the locked
dependencies and installs them from the local cache. If a `rake-compiler-dock`
update changes its image version, update the version and digests in
[`.github/scripts/native_platforms.rb`](.github/scripts/native_platforms.rb)
in the same change; native build tasks reject an image version mismatch.

Each native build produces the platform's multi-ABI gem and one
hash-named gem per supported Ruby ABI. Start with an empty `pkg` directory and
run the verifier with RubyGems 4.1 or newer on the host:

```console
bundle cache --all-platforms
bundle exec rake gem:x86_64-linux-gnu
ruby .github/scripts/verify_native_gem.rb pkg x86_64-linux-gnu
```

## License

Distributed under the MIT License. See `LICENSE.txt`.

[Back to top](#readme-top).
