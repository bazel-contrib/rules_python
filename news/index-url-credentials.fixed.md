(pypi) The values of the environment variables of
{attr}`pip.default.index_url` and {attr}`pip.parse.experimental_index_url`,
e.g. credentials, no longer leak into the lock file or the wheel repository
arguments, so machines with different values can share a lock file. The PURL
has no user name and password.
