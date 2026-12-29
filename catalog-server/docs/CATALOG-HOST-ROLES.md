# The AWS roles of the catalog host

One-time setup of the roles that let the catalog server on the host `catalog-dev` read its sources: one role for the host itself, one per AWS profile. Steps 1 to 14 set up the first six profiles; steps 15 to 20 add two buckets and the release notes. Every role only reads.

- Do the steps in order. "Step 5" always means the section with that title; the numbered lines inside a section are called items. Run the commands on the laptop, in `~/dev/scripts/catalog-server`.
- Every text to paste is complete: nothing to save, fill in or replace.
- Before each step in the browser, compare the account number at the top right of the AWS page with the number in the step. Several accounts have similar names.

Each bucket sits in the account named in its step, and its default encryption (`AES256`) needs no extra permission. Reading the files through the roles is proven by the host `status` row of [TEST-LAPTOP-CATALOG.md](../guides/TEST-LAPTOP-CATALOG.md).

## Step 1: log in

```bash
aws sso login --profile novai-dev && aws sso login --sso-session novarc
```

- **Expected:** `Successfully logged into Start URL` twice, after you confirm each in the browser. The first is for `novai-dev`, the second for the six other accounts.
- **If it differs:** the browser does not open: copy the printed address into it.

## Step 2: check whether the host role exists

```bash
aws --no-cli-pager iam get-role --role-name catalog-dev-host --profile novai-dev --query Role.Arn --output text
```

- **Expected:** `arn:aws:iam::905418409424:role/catalog-dev-host`. Skip step 3.
- **If it differs:** `NoSuchEntity`: do step 3. `SSO session ... has expired`: step 1.

## Step 3: create the host role

1. In the AWS access portal open the account **novai-dev**, number `905418409424`, as `AdministratorAccess`.
2. Search for `IAM` and open it.
3. Click **Roles** on the left, then **Create role**.
4. The page **Select trusted entity** opens. Trusted entity type: **AWS service**.
5. Use case: **EC2**, then the first option, also called **EC2**. Click **Next**.
6. The page **Add permissions** opens. Tick nothing. Click **Next**.
7. The page **Name, review, and create** opens. The field **Role name** is empty: type `catalog-dev-host` in it. Leave **Description** and the tags empty.
8. Click **Create role**.

- **Expected:** the command of step 2 prints the ARN shown there.
- **If it differs:** `already exists`: go to step 4.

## Step 4: check the account numbers

```bash
for p in ota3-dev ota3-prod swr-test novai-test novai-prod cat-prod; do echo "$p $(aws configure get sso_account_id --profile "$p")"; done
```

- **Expected:**

  ```text
  ota3-dev 778068857739
  ota3-prod 130361465534
  swr-test 443429878714
  novai-test 978364618948
  novai-prod 120569605614
  cat-prod 061051237461
  ```

- **If it differs:** a line without a number: run `../novhub-local-stack/aws-profiles-setup.sh`. Another number: stop, the texts below name the wrong account.

## Step 5: account ota3-dev-test (778068857739), create the role `catalog-dev-ota3-dev`

The names to type contain `ota3-dev`, not `ota3-dev-test`: type them exactly as written.

First the policy (what may be read), then the role (who may use it).

1. In the AWS access portal open the account **ota3-dev-test**, then `AdministratorAccess`. The top right of the AWS page must show `778068857739`: with another number, stop and open the right account.
2. Search for `IAM` and open it.
3. Click **Policies** on the left, then **Create policy**.
4. The page **Specify permissions** opens. On the line **Policy editor**, at the right, click **JSON** (next to **Visual**). Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
5. Paste this text:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": "s3:ListBucket",
         "Resource": "arn:aws:s3:::novarc-repo-unstable-dev",
         "Condition": { "StringLike": { "s3:prefix": ["dev/*"] } }
       },
       {
         "Effect": "Allow",
         "Action": "s3:ListBucket",
         "Resource": "arn:aws:s3:::novarc-artifacts-ota3-dev"
       },
       {
         "Effect": "Allow",
         "Action": "s3:GetObject",
         "Resource": [
           "arn:aws:s3:::novarc-repo-unstable-dev/dev/dists/jammy/main/binary-amd64/Packages",
           "arn:aws:s3:::novarc-artifacts-ota3-dev/novarc-bundle-*/*/ubuntu_22.04/bundle.toml",
           "arn:aws:s3:::novarc-artifacts-ota3-dev/bundle-status/novarc-bundle-*.json",
           "arn:aws:s3:::novarc-artifacts-ota3-dev/novarc-bundle-*/*/ubuntu_22.04/*-sbom.json"
         ]
       }
     ]
   }
   ```

6. Click **Next**.
7. The page **Review and create** opens. The field **Policy name** is empty: type `catalog-dev-ota3-dev-read` in it. Leave every other field as it is.
8. Click **Create policy**.
9. Click **Roles** on the left, then **Create role**.
10. The page **Select trusted entity** opens. Trusted entity type: **Custom trust policy**. An editor opens below.
11. Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
12. Paste this text:

    ```json
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Principal": { "AWS": "arn:aws:iam::905418409424:role/catalog-dev-host" },
          "Action": "sts:AssumeRole"
        }
      ]
    }
    ```

13. Click **Next**.
14. The page **Add permissions** opens. Search for `catalog-dev-ota3-dev-read`, tick it, click **Next**.
15. The page **Name, review, and create** opens. The field **Role name** is empty: type `catalog-dev-ota3-dev` in it. Leave **Description** and the tags empty.
16. Click **Create role**.

- **Expected:** the role `catalog-dev-ota3-dev` is listed, with the policy `catalog-dev-ota3-dev-read` attached.
- **If it differs:** created in the account **ota-dev**: do the section "Remove the role of step 5 from the account ota-dev" at the end of this document, then this step again. The editor shows an error: empty it and paste again, the text was not copied whole. `Invalid principal`: the host role is missing, do step 2.

## Step 6: account ota3-staging-prod (130361465534), create the role `catalog-dev-ota3-prod`

The names to type contain `ota3-prod`, not `ota3-staging-prod`: type them exactly as written.

First the policy (what may be read), then the role (who may use it).

1. In the AWS access portal open the account **ota3-staging-prod**, then `AdministratorAccess`. The top right of the AWS page must show `130361465534`: with another number, stop and open the right account.
2. Search for `IAM` and open it.
3. Click **Policies** on the left, then **Create policy**.
4. The page **Specify permissions** opens. On the line **Policy editor**, at the right, click **JSON** (next to **Visual**). Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
5. Paste this text:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": "s3:ListBucket",
         "Resource": "arn:aws:s3:::novarc-repo-stable-prod",
         "Condition": { "StringLike": { "s3:prefix": ["staging/*", "prod/*"] } }
       },
       {
         "Effect": "Allow",
         "Action": "s3:ListBucket",
         "Resource": "arn:aws:s3:::novarc-artifacts-ota3-prod"
       },
       {
         "Effect": "Allow",
         "Action": "s3:GetObject",
         "Resource": [
           "arn:aws:s3:::novarc-repo-stable-prod/staging/dists/jammy/main/binary-amd64/Packages",
           "arn:aws:s3:::novarc-repo-stable-prod/prod/dists/jammy/main/binary-amd64/Packages",
           "arn:aws:s3:::novarc-artifacts-ota3-prod/novarc-bundle-*/*/ubuntu_22.04/bundle.toml",
           "arn:aws:s3:::novarc-artifacts-ota3-prod/bundle-status/novarc-bundle-*.json",
           "arn:aws:s3:::novarc-artifacts-ota3-prod/novarc-bundle-*/*/ubuntu_22.04/*-sbom.json"
         ]
       }
     ]
   }
   ```

6. Click **Next**.
7. The page **Review and create** opens. The field **Policy name** is empty: type `catalog-dev-ota3-prod-read` in it. Leave every other field as it is.
8. Click **Create policy**.
9. Click **Roles** on the left, then **Create role**.
10. The page **Select trusted entity** opens. Trusted entity type: **Custom trust policy**. An editor opens below.
11. Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
12. Paste this text:

    ```json
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Principal": { "AWS": "arn:aws:iam::905418409424:role/catalog-dev-host" },
          "Action": "sts:AssumeRole"
        }
      ]
    }
    ```

13. Click **Next**.
14. The page **Add permissions** opens. Search for `catalog-dev-ota3-prod-read`, tick it, click **Next**.
15. The page **Name, review, and create** opens. The field **Role name** is empty: type `catalog-dev-ota3-prod` in it. Leave **Description** and the tags empty.
16. Click **Create role**.

- **Expected:** the role `catalog-dev-ota3-prod` is listed, with the policy `catalog-dev-ota3-prod-read` attached.
- **If it differs:** created in another account: in that account, under **Roles**, delete `catalog-dev-ota3-prod`, then under **Policies** delete `catalog-dev-ota3-prod-read`, and do this step again. The editor shows an error: empty it and paste again, the text was not copied whole. `Invalid principal`: the host role is missing, do step 2.

## Step 7: account swr-test (443429878714), create the role `catalog-dev-swr-test`

First the policy (what may be read), then the role (who may use it).

1. In the AWS access portal open the account **swr-test**, then `AdministratorAccess`. The top right of the AWS page must show `443429878714`: with another number, stop and open the right account.
2. Search for `IAM` and open it.
3. Click **Policies** on the left, then **Create policy**.
4. The page **Specify permissions** opens. On the line **Policy editor**, at the right, click **JSON** (next to **Visual**). Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
5. Paste this text:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": "s3:ListBucket",
         "Resource": "arn:aws:s3:::novarc-data-us-west-2-swr-test"
       },
       {
         "Effect": "Allow",
         "Action": "s3:GetObject",
         "Resource": "arn:aws:s3:::novarc-data-us-west-2-swr-test/*/NovHealth/software_version.json"
       }
     ]
   }
   ```

6. Click **Next**.
7. The page **Review and create** opens. The field **Policy name** is empty: type `catalog-dev-swr-test-read` in it. Leave every other field as it is.
8. Click **Create policy**.
9. Click **Roles** on the left, then **Create role**.
10. The page **Select trusted entity** opens. Trusted entity type: **Custom trust policy**. An editor opens below.
11. Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
12. Paste this text:

    ```json
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Principal": { "AWS": "arn:aws:iam::905418409424:role/catalog-dev-host" },
          "Action": "sts:AssumeRole"
        }
      ]
    }
    ```

13. Click **Next**.
14. The page **Add permissions** opens. Search for `catalog-dev-swr-test-read`, tick it, click **Next**.
15. The page **Name, review, and create** opens. The field **Role name** is empty: type `catalog-dev-swr-test` in it. Leave **Description** and the tags empty.
16. Click **Create role**.

- **Expected:** the role `catalog-dev-swr-test` is listed, with the policy `catalog-dev-swr-test-read` attached.
- **If it differs:** created in another account: in that account, under **Roles**, delete `catalog-dev-swr-test`, then under **Policies** delete `catalog-dev-swr-test-read`, and do this step again. The editor shows an error: empty it and paste again, the text was not copied whole. `Invalid principal`: the host role is missing, do step 2.

## Step 8: account novai-test (978364618948), create the role `catalog-dev-novai-test`

First the policy (what may be read), then the role (who may use it).

1. In the AWS access portal open the account **novai-test**, then `AdministratorAccess`. The top right of the AWS page must show `978364618948`: with another number, stop and open the right account.
2. Search for `IAM` and open it.
3. Click **Policies** on the left, then **Create policy**.
4. The page **Specify permissions** opens. On the line **Policy editor**, at the right, click **JSON** (next to **Visual**). Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
5. Paste this text:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": "s3:ListBucket",
         "Resource": "arn:aws:s3:::novarc-data-us-west-2-novai-test"
       },
       {
         "Effect": "Allow",
         "Action": "s3:GetObject",
         "Resource": "arn:aws:s3:::novarc-data-us-west-2-novai-test/*/NovHealth/software_version.json"
       }
     ]
   }
   ```

6. Click **Next**.
7. The page **Review and create** opens. The field **Policy name** is empty: type `catalog-dev-novai-test-read` in it. Leave every other field as it is.
8. Click **Create policy**.
9. Click **Roles** on the left, then **Create role**.
10. The page **Select trusted entity** opens. Trusted entity type: **Custom trust policy**. An editor opens below.
11. Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
12. Paste this text:

    ```json
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Principal": { "AWS": "arn:aws:iam::905418409424:role/catalog-dev-host" },
          "Action": "sts:AssumeRole"
        }
      ]
    }
    ```

13. Click **Next**.
14. The page **Add permissions** opens. Search for `catalog-dev-novai-test-read`, tick it, click **Next**.
15. The page **Name, review, and create** opens. The field **Role name** is empty: type `catalog-dev-novai-test` in it. Leave **Description** and the tags empty.
16. Click **Create role**.

- **Expected:** the role `catalog-dev-novai-test` is listed, with the policy `catalog-dev-novai-test-read` attached.
- **If it differs:** created in another account: in that account, under **Roles**, delete `catalog-dev-novai-test`, then under **Policies** delete `catalog-dev-novai-test-read`, and do this step again. The editor shows an error: empty it and paste again, the text was not copied whole. `Invalid principal`: the host role is missing, do step 2.

## Step 9: account novai-prod (120569605614), create the role `catalog-dev-novai-prod`

First the policy (what may be read), then the role (who may use it).

1. In the AWS access portal open the account **novai-prod**, then `AdministratorAccess`. The top right of the AWS page must show `120569605614`: with another number, stop and open the right account.
2. Search for `IAM` and open it.
3. Click **Policies** on the left, then **Create policy**.
4. The page **Specify permissions** opens. On the line **Policy editor**, at the right, click **JSON** (next to **Visual**). Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
5. Paste this text:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": "s3:ListBucket",
         "Resource": "arn:aws:s3:::novarc-data-us-west-2-novai-prod"
       },
       {
         "Effect": "Allow",
         "Action": "s3:GetObject",
         "Resource": "arn:aws:s3:::novarc-data-us-west-2-novai-prod/*/NovHealth/software_version.json"
       }
     ]
   }
   ```

6. Click **Next**.
7. The page **Review and create** opens. The field **Policy name** is empty: type `catalog-dev-novai-prod-read` in it. Leave every other field as it is.
8. Click **Create policy**.
9. Click **Roles** on the left, then **Create role**.
10. The page **Select trusted entity** opens. Trusted entity type: **Custom trust policy**. An editor opens below.
11. Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
12. Paste this text:

    ```json
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Principal": { "AWS": "arn:aws:iam::905418409424:role/catalog-dev-host" },
          "Action": "sts:AssumeRole"
        }
      ]
    }
    ```

13. Click **Next**.
14. The page **Add permissions** opens. Search for `catalog-dev-novai-prod-read`, tick it, click **Next**.
15. The page **Name, review, and create** opens. The field **Role name** is empty: type `catalog-dev-novai-prod` in it. Leave **Description** and the tags empty.
16. Click **Create role**.

- **Expected:** the role `catalog-dev-novai-prod` is listed, with the policy `catalog-dev-novai-prod-read` attached.
- **If it differs:** created in another account: in that account, under **Roles**, delete `catalog-dev-novai-prod`, then under **Policies** delete `catalog-dev-novai-prod-read`, and do this step again. The editor shows an error: empty it and paste again, the text was not copied whole. `Invalid principal`: the host role is missing, do step 2.

## Step 10: account cat-prod (061051237461), create the role `catalog-dev-cat-prod`

First the policy (what may be read), then the role (who may use it).

1. In the AWS access portal open the account **cat-prod**, then `AdministratorAccess`. The top right of the AWS page must show `061051237461`: with another number, stop and open the right account.
2. Search for `IAM` and open it.
3. Click **Policies** on the left, then **Create policy**.
4. The page **Specify permissions** opens. On the line **Policy editor**, at the right, click **JSON** (next to **Visual**). Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
5. Paste this text:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": "s3:ListBucket",
         "Resource": "arn:aws:s3:::novarc-data-us-west-2-cat-prod"
       },
       {
         "Effect": "Allow",
         "Action": "s3:GetObject",
         "Resource": "arn:aws:s3:::novarc-data-us-west-2-cat-prod/*/NovHealth/software_version.json"
       }
     ]
   }
   ```

6. Click **Next**.
7. The page **Review and create** opens. The field **Policy name** is empty: type `catalog-dev-cat-prod-read` in it. Leave every other field as it is.
8. Click **Create policy**.
9. Click **Roles** on the left, then **Create role**.
10. The page **Select trusted entity** opens. Trusted entity type: **Custom trust policy**. An editor opens below.
11. Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
12. Paste this text:

    ```json
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Principal": { "AWS": "arn:aws:iam::905418409424:role/catalog-dev-host" },
          "Action": "sts:AssumeRole"
        }
      ]
    }
    ```

13. Click **Next**.
14. The page **Add permissions** opens. Search for `catalog-dev-cat-prod-read`, tick it, click **Next**.
15. The page **Name, review, and create** opens. The field **Role name** is empty: type `catalog-dev-cat-prod` in it. Leave **Description** and the tags empty.
16. Click **Create role**.

- **Expected:** the role `catalog-dev-cat-prod` is listed, with the policy `catalog-dev-cat-prod-read` attached.
- **If it differs:** created in another account: in that account, under **Roles**, delete `catalog-dev-cat-prod`, then under **Policies** delete `catalog-dev-cat-prod-read`, and do this step again. The editor shows an error: empty it and paste again, the text was not copied whole. `Invalid principal`: the host role is missing, do step 2.

## Step 11: check the six roles

```bash
for p in ota3-dev ota3-prod swr-test novai-test novai-prod cat-prod; do aws --no-cli-pager iam get-role --role-name "catalog-dev-$p" --profile "$p" --query Role.Arn --output text; done
```

- **Expected:**

  ```text
  arn:aws:iam::778068857739:role/catalog-dev-ota3-dev
  arn:aws:iam::130361465534:role/catalog-dev-ota3-prod
  arn:aws:iam::443429878714:role/catalog-dev-swr-test
  arn:aws:iam::978364618948:role/catalog-dev-novai-test
  arn:aws:iam::120569605614:role/catalog-dev-novai-prod
  arn:aws:iam::061051237461:role/catalog-dev-cat-prod
  ```

- **If it differs:** `NoSuchEntity`: the error names the role; do its step: `catalog-dev-ota3-dev` step 5, `catalog-dev-ota3-prod` step 6, `catalog-dev-swr-test` step 7, `catalog-dev-novai-test` step 8, `catalog-dev-novai-prod` step 9, `catalog-dev-cat-prod` step 10. `SSO session ... has expired`: step 1.

## Step 12: account novai-dev (905418409424), let the host role use the six roles

The role `catalog-dev-host` exists since step 3. This step opens it and adds one permission to it. No new role is created.

1. In the AWS access portal open the account **novai-dev**, number `905418409424`, as `AdministratorAccess`.
2. Search for `IAM` and open it.
3. Click **Roles** on the left: the list of roles opens.
4. In the search box above the list (not the one at the top of the page) type `catalog-dev-host`: one role is left in the list.
5. Click its name, `catalog-dev-host`: the page of that role opens, on the tab **Permissions**.
6. At the right of **Permissions policies**, click the button **Add permissions**: a small menu opens. Click **Create inline policy**.
7. The page **Specify permissions** opens. On the line **Policy editor**, at the right, click **JSON** (next to **Visual**). Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
8. Paste this text:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": "sts:AssumeRole",
         "Resource": [
           "arn:aws:iam::778068857739:role/catalog-dev-ota3-dev",
           "arn:aws:iam::130361465534:role/catalog-dev-ota3-prod",
           "arn:aws:iam::443429878714:role/catalog-dev-swr-test",
           "arn:aws:iam::978364618948:role/catalog-dev-novai-test",
           "arn:aws:iam::120569605614:role/catalog-dev-novai-prod",
           "arn:aws:iam::061051237461:role/catalog-dev-cat-prod"
         ]
       }
     ]
   }
   ```

9. Click **Next**.
10. The page **Review and create** opens. The field **Policy name** is empty: type `assume-catalog-roles` in it. Leave every other field as it is.
11. Click **Create policy**.

- **Expected:** the page of the role opens again and `assume-catalog-roles` is listed under **Permissions policies**.
- **If it differs:** the search in item 4 finds no role: the top right must show `905418409424`; if it does, do step 3. The editor shows an error: empty it and paste again, the text was not copied whole.

## Step 13: put the six roles in the settings

On the laptop, open the file `~/dev/scripts/catalog-server/catalog-host.conf` in your editor. Replace the `PROFILE=dev` rows of these six names with the rows below, and save. Leave every other row as it is.

```text
PROFILE=dev|ota3-dev|arn:aws:iam::778068857739:role/catalog-dev-ota3-dev
PROFILE=dev|ota3-prod|arn:aws:iam::130361465534:role/catalog-dev-ota3-prod
PROFILE=dev|swr-test|arn:aws:iam::443429878714:role/catalog-dev-swr-test
PROFILE=dev|novai-test|arn:aws:iam::978364618948:role/catalog-dev-novai-test
PROFILE=dev|novai-prod|arn:aws:iam::120569605614:role/catalog-dev-novai-prod
PROFILE=dev|cat-prod|arn:aws:iam::061051237461:role/catalog-dev-cat-prod
```

Check:

```bash
grep -c '^PROFILE=dev.*arn:' catalog-host.conf
```

- **Expected:** `6` or more
- **If it differs:** a row is missing its ARN: paste the six rows again.

## Step 14: account novai-dev (905418409424), give the host its role

The host is the EC2 instance `catalog-dev`. This step connects the role `catalog-dev-host` to it.

1. In the AWS access portal open the account **novai-dev**, number `905418409424`, as `AdministratorAccess`.
2. Search for `EC2` and open it. The region at the top right is `us-west-2` (Oregon).
3. Click **Instances** on the left: the list of instances opens.
4. In the search box above the list type `catalog-dev` and press Enter.
5. Tick the box at the left of the instance `catalog-dev`.
6. Click the button **Actions** above the list, then **Security**, then **Modify IAM role**.
7. The page **Modify IAM role** opens. In the list **IAM role** choose `catalog-dev-host`.
8. Click **Update IAM role**.

- **Expected:** click the instance `catalog-dev`: on the tab **Security**, **IAM Role** shows `catalog-dev-host`.
- **If it differs:** the role is not offered: step 2.

## More sources: two dev buckets and the release notes

Steps 15 to 20 add three roles to the six above. Steps 1 to 14 must be done.

| Step | Source | Account |
|---|---|---|
| 16 | bucket `novarc-data-us-west-2-dev`: software reports of robots | swr-dev |
| 17 | bucket `novarc-data-us-west-2-cat-dev`: software reports of robots | novai-dev |
| 18 | table `unstable-changelogs`: release notes, by bundle name and version | ota3-releases-unstable |

The account ota3-releases-stable holds no bucket and no table. Its step is added here when its table exists.

## Step 15: log in and check the three accounts

```bash
../novhub-local-stack/aws-profiles-setup.sh --only novarc-artifacts,novai-dev,ota3-releases-unstable
```

- **Expected:** the last line is `all 3 profile(s) ok`, and the table above it shows:

  | PROFILE | ACCOUNT | STATUS |
  |---|---|---|
  | novarc-artifacts (the account swr-dev) | 059112178074 | ok |
  | novai-dev | 905418409424 | ok |
  | ota3-releases-unstable | 630584541354 | ok |

- **If it differs:** a login has expired: run the command that the script prints, then this step again. `wrong account`: stop, the texts below name another account.

## Step 16: account swr-dev (059112178074), create the role `catalog-dev-novarc-artifacts`

The names to type contain `novarc-artifacts`, not `swr-dev`: type them exactly as written.

First the policy (what may be read), then the role (who may use it).

1. In the AWS access portal open the account **swr-dev**, then `AdministratorAccess`. The top right of the AWS page must show `059112178074`: with another number, stop and open the right account.
2. Search for `IAM` and open it.
3. Click **Policies** on the left, then **Create policy**.
4. The page **Specify permissions** opens. On the line **Policy editor**, at the right, click **JSON** (next to **Visual**). Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
5. Paste this text:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": "s3:ListBucket",
         "Resource": "arn:aws:s3:::novarc-data-us-west-2-dev"
       },
       {
         "Effect": "Allow",
         "Action": "s3:GetObject",
         "Resource": "arn:aws:s3:::novarc-data-us-west-2-dev/*/NovHealth/software_version.json"
       }
     ]
   }
   ```

6. Click **Next**.
7. The page **Review and create** opens. The field **Policy name** is empty: type `catalog-dev-novarc-artifacts-read` in it. Leave every other field as it is.
8. Click **Create policy**.
9. Click **Roles** on the left, then **Create role**.
10. The page **Select trusted entity** opens. Trusted entity type: **Custom trust policy**. An editor opens below.
11. Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
12. Paste this text:

    ```json
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Principal": {
            "AWS": "arn:aws:iam::905418409424:role/catalog-dev-host"
          },
          "Action": "sts:AssumeRole"
        }
      ]
    }
    ```

13. Click **Next**.
14. The page **Add permissions** opens. Search for `catalog-dev-novarc-artifacts-read`, tick it, click **Next**.
15. The page **Name, review, and create** opens. The field **Role name** is empty: type `catalog-dev-novarc-artifacts` in it. Leave **Description** and the tags empty.
16. Click **Create role**.

- **Expected:** the role `catalog-dev-novarc-artifacts` is listed, with the policy `catalog-dev-novarc-artifacts-read` attached.
- **If it differs:** created in another account: in that account, under **Roles**, delete `catalog-dev-novarc-artifacts`, then under **Policies** delete `catalog-dev-novarc-artifacts-read`, and do this step again. The editor shows an error: empty it and paste again, the text was not copied whole.

## Step 17: account novai-dev (905418409424), create the role `catalog-dev-novai-dev`

The host role `catalog-dev-host` is in this account too. This step makes a second role; it does not change that one.

First the policy (what may be read), then the role (who may use it).

1. In the AWS access portal open the account **novai-dev**, then `AdministratorAccess`. The top right of the AWS page must show `905418409424`: with another number, stop and open the right account.
2. Search for `IAM` and open it.
3. Click **Policies** on the left, then **Create policy**.
4. The page **Specify permissions** opens. On the line **Policy editor**, at the right, click **JSON** (next to **Visual**). Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
5. Paste this text:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": "s3:ListBucket",
         "Resource": "arn:aws:s3:::novarc-data-us-west-2-cat-dev"
       },
       {
         "Effect": "Allow",
         "Action": "s3:GetObject",
         "Resource": "arn:aws:s3:::novarc-data-us-west-2-cat-dev/*/NovHealth/software_version.json"
       }
     ]
   }
   ```

6. Click **Next**.
7. The page **Review and create** opens. The field **Policy name** is empty: type `catalog-dev-novai-dev-read` in it. Leave every other field as it is.
8. Click **Create policy**.
9. Click **Roles** on the left, then **Create role**.
10. The page **Select trusted entity** opens. Trusted entity type: **Custom trust policy**. An editor opens below.
11. Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
12. Paste this text:

    ```json
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Principal": {
            "AWS": "arn:aws:iam::905418409424:role/catalog-dev-host"
          },
          "Action": "sts:AssumeRole"
        }
      ]
    }
    ```

13. Click **Next**.
14. The page **Add permissions** opens. Search for `catalog-dev-novai-dev-read`, tick it, click **Next**.
15. The page **Name, review, and create** opens. The field **Role name** is empty: type `catalog-dev-novai-dev` in it. Leave **Description** and the tags empty.
16. Click **Create role**.

- **Expected:** the role `catalog-dev-novai-dev` is listed, with the policy `catalog-dev-novai-dev-read` attached.
- **If it differs:** created in another account: in that account, under **Roles**, delete `catalog-dev-novai-dev`, then under **Policies** delete `catalog-dev-novai-dev-read`, and do this step again. The editor shows an error: empty it and paste again, the text was not copied whole.

## Step 18: account ota3-releases-unstable (630584541354), create the role `catalog-dev-ota3-releases-unstable`

Do this step when the owners of the account have agreed. Without it, steps 19 and 20 work for the two buckets.

First the policy (what may be read), then the role (who may use it).

1. In the AWS access portal open the account **ota3-releases-unstable**, then `AdministratorAccess`. The top right of the AWS page must show `630584541354`: with another number, stop and open the right account.
2. Search for `IAM` and open it.
3. Click **Policies** on the left, then **Create policy**.
4. The page **Specify permissions** opens. On the line **Policy editor**, at the right, click **JSON** (next to **Visual**). Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
5. Paste this text:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": [
           "dynamodb:DescribeTable",
           "dynamodb:GetItem",
           "dynamodb:BatchGetItem",
           "dynamodb:Query",
           "dynamodb:Scan"
         ],
         "Resource": "arn:aws:dynamodb:us-west-2:630584541354:table/unstable-changelogs"
       }
     ]
   }
   ```

6. Click **Next**.
7. The page **Review and create** opens. The field **Policy name** is empty: type `catalog-dev-ota3-releases-unstable-read` in it. Leave every other field as it is.
8. Click **Create policy**.
9. Click **Roles** on the left, then **Create role**.
10. The page **Select trusted entity** opens. Trusted entity type: **Custom trust policy**. An editor opens below.
11. Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
12. Paste this text:

    ```json
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Principal": {
            "AWS": "arn:aws:iam::905418409424:role/catalog-dev-host"
          },
          "Action": "sts:AssumeRole"
        }
      ]
    }
    ```

13. Click **Next**.
14. The page **Add permissions** opens. Search for `catalog-dev-ota3-releases-unstable-read`, tick it, click **Next**.
15. The page **Name, review, and create** opens. The field **Role name** is empty: type `catalog-dev-ota3-releases-unstable` in it. Leave **Description** and the tags empty.
16. Click **Create role**.
17. On the laptop, open the file `~/dev/scripts/catalog-server/catalog-host.conf` in your editor. Paste this row under the last row that starts with `PROFILE=dev`, and save:

    ```text
    PROFILE=dev|ota3-releases-unstable|arn:aws:iam::630584541354:role/catalog-dev-ota3-releases-unstable
    ```

- **Expected:** the role `catalog-dev-ota3-releases-unstable` is listed, with the policy `catalog-dev-ota3-releases-unstable-read` attached.
- **If it differs:** created in another account: in that account, under **Roles**, delete `catalog-dev-ota3-releases-unstable`, then under **Policies** delete `catalog-dev-ota3-releases-unstable-read`, and do this step again. The editor shows an error: empty it and paste again, the text was not copied whole.

## Step 19: account novai-dev (905418409424), let the host role use the nine roles

This step changes the permission `assume-catalog-roles` of step 12. The text already names the role of step 18; it may be made later.

1. In the AWS access portal open the account **novai-dev**, number `905418409424`, as `AdministratorAccess`.
2. Search for `IAM` and open it.
3. Click **Roles** on the left. In the search box above the list type `catalog-dev-host`, then click the name `catalog-dev-host`.
4. On the tab **Permissions**, under **Permissions policies**, click the name `assume-catalog-roles`, then **Edit**.
5. Click **JSON**. Click inside the editor, press Ctrl+A, then Delete: the editor is empty.
6. Paste this text:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": "sts:AssumeRole",
         "Resource": [
           "arn:aws:iam::778068857739:role/catalog-dev-ota3-dev",
           "arn:aws:iam::130361465534:role/catalog-dev-ota3-prod",
           "arn:aws:iam::443429878714:role/catalog-dev-swr-test",
           "arn:aws:iam::978364618948:role/catalog-dev-novai-test",
           "arn:aws:iam::120569605614:role/catalog-dev-novai-prod",
           "arn:aws:iam::061051237461:role/catalog-dev-cat-prod",
           "arn:aws:iam::059112178074:role/catalog-dev-novarc-artifacts",
           "arn:aws:iam::905418409424:role/catalog-dev-novai-dev",
           "arn:aws:iam::630584541354:role/catalog-dev-ota3-releases-unstable"
         ]
       }
     ]
   }
   ```

7. Click **Next**, then **Save changes**.

- **Expected:** the page of the role opens again and `assume-catalog-roles` is listed under **Permissions policies**.
- **If it differs:** no `assume-catalog-roles` in the list: do step 12, then this step. The editor shows an error: empty it and paste again, the text was not copied whole.

## Step 20: check the roles from the server

```bash
./catalog-host.sh --env dev config
```

- **Expected:** one line `profile ... gives credentials` for each role: eight, or nine with step 18. `novarc-artifacts` and `novai-dev` are among them.
- **If it differs:** `profile ... gives no credentials`: the line names the role. `novarc-artifacts`: step 16. `novai-dev`: step 17. `ota3-releases-unstable`: step 18. All three roles exist: step 19. A role made less than a minute ago: wait a minute, then this step again.

## Remove the role of step 5 from the account ota-dev

Only needed when step 5 was done in **ota-dev** (`983200741816`) instead of **ota3-dev-test** (`778068857739`). It removes one role and one policy, both made by hand in step 5. The right ones have the same names in **ota3-dev-test** and must stay, so the account number is checked before each deletion. Every item can be repeated: what is already gone is skipped.

Sign in and check the account:

1. Open the AWS access portal, open the account **ota-dev**, then `AdministratorAccess`.
   - **Expected:** the top right of the AWS page shows `ota-dev (983200741816)`.
   - **If it differs:** stop. With `778068857739` you are in the account whose role must stay. Close the tab and open **ota-dev**.
2. Search for `IAM` and open it. Click **Roles** on the left. In the search box above the list type `catalog-dev-ota3-dev`.
   - **Expected:** one role, `catalog-dev-ota3-dev`, with trusted entity `Account: 905418409424`.
   - **If it differs:** no role: it is already deleted, go to item 7. Another trusted entity: stop, this is not the role of step 5.

Check that nothing uses the role:

3. Look at the column **Last activity** of that role.
   - **Expected:** `-`: it was never used.
   - **If it differs:** a time is shown: stop, something used the role; find out what before deleting.
4. Click the name `catalog-dev-ota3-dev`. Look at the tab **Permissions**, then the tab **Trust relationships**.
   - **Expected:** one policy, `catalog-dev-ota3-dev-read`; the trust text names only `arn:aws:iam::905418409424:role/catalog-dev-host`. That host role may use the roles of steps 12 and 19 only, and none of them is in **ota-dev**, so it cannot use this one.
   - **If it differs:** another policy or another name: stop, somebody changed the role.

Delete the role:

5. Check that the top right still shows `983200741816`. On the page of the role click **Delete**.
   - **Expected:** a window asks you to type the name of the role.
   - **If it differs:** no **Delete** button: you are not signed in as `AdministratorAccess`, go back to item 1.
6. Type `catalog-dev-ota3-dev` and confirm with **Delete**.
   - **Expected:** a green line says that the role is deleted.
   - **If it differs:** a red line: read the reason and stop.

Check and delete the policy:

7. Click **Policies** on the left. In the search box above the list type `catalog-dev-ota3-dev-read`.
   - **Expected:** one policy, type `Customer managed`.
   - **If it differs:** no policy: it is already deleted, go to item 10.
8. Click its name, then the tab **Entities attached**.
   - **Expected:** no entity in either list: nothing uses the policy.
   - **If it differs:** the role `catalog-dev-ota3-dev`: do items 2 to 6. Any other name: stop, something else uses the policy.
9. Check that the top right still shows `983200741816`. Click **Delete**, type `catalog-dev-ota3-dev-read`, confirm with **Delete**.
   - **Expected:** a green line says that the policy is deleted.
   - **If it differs:** the message says that the policy is attached: go back to item 8.

Final check:

10. In **ota-dev**, search once more under **Roles** for `catalog-dev-ota3-dev`, and under **Policies** for `catalog-dev-ota3-dev-read`.
    - **Expected:** both lists are empty.
    - **If it differs:** go back to item 2 for the role, to item 7 for the policy.
11. On the laptop, run this command:

    ```bash
    for p in ota3-dev ota3-prod swr-test novai-test novai-prod cat-prod; do aws --no-cli-pager iam get-role --role-name "catalog-dev-$p" --profile "$p" --query Role.Arn --output text; done
    ```

    - **Expected:** six lines, the first one `arn:aws:iam::778068857739:role/catalog-dev-ota3-dev`: the right role is still there. The removal is done.
    - **If it differs:** `NoSuchEntity` for `catalog-dev-ota3-dev`: the right role was deleted too; do the section "Step 5" above again, in **ota3-dev-test**. `SSO session ... has expired`: run the command of the section "Step 1: log in", then this command again.
