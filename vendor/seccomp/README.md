# vendored: Docker's default seccomp profile

`moby-v27.5.1-default.json` is `profiles/seccomp/default.json` from
[moby/moby](https://github.com/moby/moby) at tag `v27.5.1`, unchanged.

Docker's Engine ships this profile as its default; the launcher passes it to the
tunnel container explicitly, because Docker Desktop reports its daemon default
as "unconfined". `../seccomp/build.sh` derives `../seccomp/userns.json` from
it for the agent container.

Copyright (c) Docker, Inc. and contributors, licensed under the Apache
License, Version 2.0: https://github.com/moby/moby/blob/v27.5.1/LICENSE
