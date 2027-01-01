# Documentation

Start with the [README](../README.md) of the repository ([in Turkish](../README.tr.md)). From there:

## To understand the project

| Document | What it explains |
|---|---|
| [architecture.md](architecture.md) | How a request becomes tokens: modules, the life of a request, products as jobs, the worker thread, state and its versions, speculative decoding, LoRA adapters, other models, the macOS layer |
| [model.md](model.md) | What the model computes for a token, in plain words, with the sizes that matter |
| [hardware.md](hardware.md) | The processor the engine is written for, what was taken into account for each of its properties, and what the program finds and chooses on another machine |
| [performance.md](performance.md) | Where the time goes, how the speed was reached, what did not help, and the limit of the memory bus |
| [testing.md](testing.md) | How correctness is established against llama.cpp, and what the test suite covers |

## To use it

| Document | What it holds |
|---|---|
| [usage.md](usage.md) | Building, the server and its routes, options, commands, limits |
| [../deploy/install](../deploy/install) | The installer of the systemd user service ([usage.md](usage.md#as-a-service)); [../deploy/inferasm.service](../deploy/inferasm.service) is such a unit as an example |
| [../deploy/mbp2019/](../deploy/mbp2019/README.md) | An installer for the MacBook: inferasm, a faster engine with a small model, and a chat page |
| [machines/](machines/) | The machines the engine has run on, one record each: [dl360p.md](machines/dl360p.md) (the development server), [laptop.md](machines/laptop.md), [mbp2019.md](machines/mbp2019.md) (the macOS build), [ryzen7950x.md](machines/ryzen7950x.md) (AVX-512) |

## The record

These are the authoritative sources. The overviews above explain and link to them.

| Document | What it owns |
|---|---|
| [../SPEC.md](../SPEC.md) | The mathematics of the forward pass, read from llama.cpp's implementation, with what could not be determined (section 14) |
| [decisions.md](decisions.md) | Decisions D1 to D186: what was chosen, why, and what was measured, including what was tried and rejected |
| [plan.md](plan.md) | Milestones M1 to M10, measured results, acceptance criteria of the forward pass, open items |
| [standards.md](standards.md) | Engineering rules R1 to R6 |
| [agent-engineering.md](agent-engineering.md) | The map of sources for work on the code: code map, test identities, environment, workflow |
| [reviews/perf-review-2026-12-07.md](reviews/perf-review-2026-12-07.md) | The first performance review, of the single-threaded version; a historical record |

## Machines

One branch. What is specific to a machine is in [machines/](machines/) and, for the
development server, in [`deploy/dl360p/`](../deploy/dl360p/) (its `local.mk` and service
unit); see the [README](../README.md#machines).

[arm64.md](arm64.md) is the plan and the record of the AArch64 port under `a64/`.

## Figures

The figures in `img/` are drawn by [`tools/figures.py`](../tools/figures.py)
(`python3 tools/figures.py` from the repository root). The numbers of the charts are in
that script and come from [plan.md](plan.md). It draws them a
second time in Turkish, in `img/tr/`; a text without a translation stops it. The logo in
`img/logo/` is written by [`tools/logo.py`](../tools/logo.py), which holds its pixels as text.

## The web page

GitHub Pages serves this directory: [`index.html`](index.html) is the landing page of the
project, <https://adilhtepe.github.io/inferasm/>, and [`tr/index.html`](tr/index.html) the same
in Turkish. [`tools/webpage.py`](../tools/webpage.py) writes both (`python3 tools/webpage.py` from the
repository root); `site.css` and `site.js` are written by hand, and `.nojekyll` keeps GitHub
from turning the other documents into pages. The page has no numbers of its own: the script
reads them from the two READMEs and stops when they say something else than the page
repeats, so run it after a README has changed.

| | |
|---|---|
| [overview](img/overview.svg) | The program from the socket to the memory bus |
| [speed](img/speed.svg) | Generation speed against llama.cpp |
| [block](img/block.svg) | One block of the model |
| [numa](img/numa.svg) | A matrix on the two sockets |
| [cache](img/cache.svg) | The processor as the engine sees it |
| [budget](img/budget.svg) | The time of one pass and the bound of the bus |
| [steps](img/steps.svg) | How the speed was reached |
| [speculative](img/speculative.svg) | Speculative decoding |
