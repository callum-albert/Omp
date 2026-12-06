#!/usr/bin/python3
import json, os, sys
if sys.argv[1:3] == ['config', 'list']:
    print(json.dumps({'test.enabled': {'value': False, 'type': 'boolean', 'description': 'fixture'}, 'isolated': {'value': os.path.realpath(os.getcwd()) == os.path.realpath(os.environ.get('PI_CODING_AGENT_DIR', '/nonexistent')) and os.environ.get('OMP_PROFILE') == '' and 'DEEPSEEK_API_KEY' not in os.environ}}))
elif sys.argv[1:3] == ['config', 'get']:
    print(json.dumps({'key': sys.argv[3], 'value': True}))
else:
    sys.exit(2)
