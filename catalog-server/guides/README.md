# Catalog guides

Every guide to follow is listed here. Reference documents are in [catalog-server/README.md](../README.md).

## On the laptop

| Guide | What it tests | When |
|---|---|---|
| [TEST-LAPTOP-CATALOG](TEST-LAPTOP-CATALOG.md) | build, install, control, HTTPS, tests and removal of the catalog; steps 51 to 75 do the same on EC2 | first, and after a change in the catalog |
| [TEST-LAPTOP-SERVER-ACCOUNT](TEST-LAPTOP-SERVER-ACCOUNT.md) | update of an installed catalog to the server with its own Linux account, then removal and install from zero | after a change in accounts, file rights or the installer |
| [TEST-LAPTOP-WEB-APP](TEST-LAPTOP-WEB-APP.md) | the web test app, with the catalog of the laptop | after a change in the app |
| [TEST-LAPTOP-RELEASE-NOTES](TEST-LAPTOP-RELEASE-NOTES.md) | release notes and SBOM, and a sync with a blocked bucket | after a change in either |
| [TEST-LAPTOP-ROBOT-DATA](TEST-LAPTOP-ROBOT-DATA.md) | the stored robot data against the reports on S3 | after a sync |
| [TEST-LAPTOP-MOCK-ROBOTS](TEST-LAPTOP-MOCK-ROBOTS.md) | the generator of mock robots | after a change in the generator |
| [TEST-LAPTOP-END-TO-END](TEST-LAPTOP-END-TO-END.md) | build, install, tests, sync and API in one command | after a change in the catalog, before a release |
| [TEST-LAPTOP-STACKED-PRS](TEST-LAPTOP-STACKED-PRS.md) | pull request 1 of catalog-server split into ten draft pull requests | once, then after each merge |

## On EC2

| Guide | What it tests | When |
|---|---|---|
| [TEST-EC2-CATALOG](TEST-EC2-CATALOG.md) | creation of the server and the first connection from the laptop | once per new server |
| [TEST-EC2-WEB-APP](TEST-EC2-WEB-APP.md) | the catalog and the web test app installed on `catalog-dev`, opened at `http://catalog-dev` | after TEST-LAPTOP-CATALOG |
| [TEST-EC2-SERVER-ACCOUNT](TEST-EC2-SERVER-ACCOUNT.md) | the same on `catalog-dev`, and that the server cannot reach the AWS credentials of the host | after TEST-LAPTOP-SERVER-ACCOUNT |
| [TEST-EC2-DEV-BUCKETS](TEST-EC2-DEV-BUCKETS.md) | the catalog on `catalog-dev` reads the two dev buckets of robot data | after steps 15 to 20 of [CATALOG-HOST-ROLES](../docs/CATALOG-HOST-ROLES.md) |
| [TEST-EC2-RELEASE-NOTES](TEST-EC2-RELEASE-NOTES.md) | release notes and SBOM on `catalog-dev`, and the installer with broken AWS profiles | after TEST-LAPTOP-RELEASE-NOTES |
