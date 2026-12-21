"""Store one SecureString in SSM, its value read from stdin (make secrets pipes the hidden dialog into it), so the
value never appears in an argument list, a file or a log. Runs with the AWS CLI's own Python, which carries botocore
(the CLI build here reads no JSON from a pipe, so put-parameter --cli-input-json file:///dev/stdin cannot be used).

    <hidden dialog> | <aws CLI python> tools/put_secret.py --name /flotilla-live/hf_token --region us-east-1"""
import argparse
import sys

try:
    from awscli.botocore.session import get_session   # AWS CLI v2 vendors botocore here
except ImportError:
    from botocore.session import get_session

ap = argparse.ArgumentParser()
ap.add_argument("--name", required=True)
ap.add_argument("--region", required=True)
a = ap.parse_args()
value = sys.stdin.read().strip()
if not value:
    sys.exit("empty value (dialog cancelled?): nothing stored")
r = get_session().create_client("ssm", region_name=a.region).put_parameter(
    Name=a.name, Value=value, Type="SecureString", Overwrite=True)
del value
print(f"stored {a.name}, version {r['Version']}")
