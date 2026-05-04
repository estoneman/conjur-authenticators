from __future__ import annotations

import argparse
from jinja2 import Environment, FileSystemLoader
from jinja2 import exceptions
import json
import os
import sys

TEMPLATES_DIR = os.environ.get('TEMPLATES_DIR', 'policy/templates')


def valid_variable(var: str) -> bool:
    return len(var.split('=')) == 2


def render(name, templates=TEMPLATES_DIR, **kwargs):
    if not os.path.isdir(templates):
        print(f"{templates}: directory not found")
        return None

    env = Environment(loader=FileSystemLoader(templates))
    if not name.endswith('.j2'):
        name += '.j2'

    try:
        template = env.get_template(name)
        return template.render(**kwargs)
    except exceptions.TemplateNotFound:
        print(f"{name} not found in {templates}")
        print(f"{templates}:")
        return None


def main() -> None:
    parser = argparse.ArgumentParser(
        prog='render-template',
        description='renders a jinja2 template',
        epilog='author | ethan stoneman'
    )
    parser.add_argument(
        '--template', '-t',
        help='name of template to render (with or without .j2 extension)',
        dest='template',
        required=True,
    )
    parser.add_argument(
        '--directory', '-d',
        help='directory where this tool should look for templates',
        dest='directory',
        required=False,
        default=TEMPLATES_DIR,
    )
    parser.add_argument(
        '--output', '-o',
        help=(
            'where to send rendered output as a directory. this will be created'
            ' if it does not exist'
        ),
        dest='output',
        required=False,
        default='.',
    )
    parser.add_argument(
        '--variables-file', '-f',
        dest='variables_file',
        help=(
            'path to JSON file containing variables required to render the'
            'template'
        ),
        required=True
    )

    args = parser.parse_args()

    try:
        with open(args.variables_file, mode='r', encoding='utf-8') as fp:
            variables = json.load(fp)
    except FileNotFoundError:
        print(f"{args.variables_file}: file not found")
        sys.exit(1)
    except json.JSONDecodeError:
        print(f"{v}: invalid json")
        sys.exit(1)

    content = render(
        args.template,
        templates=args.directory,
        **variables
    )
    if content is None:
        sys.exit(1)

    if not os.path.isdir(args.output):
        os.makedirs(args.output, exist_ok=True)

    with open(
        os.path.join(
            args.output,
            args.template.rstrip('.j2')
        ),
        mode='w',
        encoding='utf-8'
    ) as fp:
        fp.write(content)


if __name__ == '__main__':
    main()
