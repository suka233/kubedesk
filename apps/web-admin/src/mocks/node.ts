import { setupServer } from "msw/node";
import { handlers } from "./handlers";

/** Request interception for component tests; same handlers as the browser mock. */
export const server = setupServer(...handlers);
