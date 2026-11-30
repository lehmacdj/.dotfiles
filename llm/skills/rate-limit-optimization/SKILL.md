---
name: rate-limit-optimization
description: Pace multi-agent work when a five-hour usage limit is close or has interrupted a run.
---

# Rate limit optimization

Let agents already making progress with warm context keep working. A long wait for the next window can make cached reads less useful, so interrupting several agents can mean paying the cost of reading their context again.

If a run hits the limit, resume one or two agents at a time. Favor work that can finish in the same window, then start the next task as capacity opens up. Where practical, have each agent save finished pieces as it goes and resume that agent with its existing context.

Use the tail of the window even when the next task will carry over. For example, once the writers finish and their chapters are combined, start the checker immediately. If several new tasks would all need to resume after the reset, start one and queue the others.
