#!/bin/sh
exec sh "$(dirname "$0")/deploy.sh" rollback
