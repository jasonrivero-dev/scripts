# Test on the laptop: robot data against S3

`./robot-verify.sh` reads each robot's software report from S3 and compares every program in it with what the catalog stored. It proves whether the robot data is correct. It changes nothing on S3 or in the catalog.

Run it from `~/dev/scripts/catalog-server`.

## 1. Run the check

| Step | Who | Command or action | Expected | If it differs |
|------|-----|-------------------|----------|---------------|
| 1 | You | `./robot-verify.sh` | `already logged in` or `logged in` for each AWS profile, then `database: N robots read` | The AWS login opens in your browser: confirm it, and the script goes on by itself |
| 2 | You | Wait for the last lines | `== Result: PASS`, then `report saved` | `FAIL`: go to section 2 |

The report is saved in `local/robot-verify/report.txt` (not in git). The next run replaces it.

## 2. What the results mean

Section 1 of the report counts the robots of each bucket. Section 2 lists every robot that does not match, and why.

| Result | Meaning | What to do |
|--------|---------|------------|
| `match` | The catalog holds exactly what the robot sent | Nothing |
| `different` | The catalog read this same file and stored something else | A defect in the catalog: it must be fixed |
| `changed` | The robot sent a new file after the catalog last read S3 | `./cat-ctl.sh ingest`, then run the check again |
| `missing` | The robot has a report and the catalog does not know the robot | `./cat-ctl.sh ingest`, then run the check again; still `missing` is a defect |
| `gone` | The catalog holds a robot that has no report on S3 now | Its report was removed from S3 after the catalog read it |
| `failed` | The file could not be read from S3; the line shows the AWS error | Run the check again |

The other sections do not make the check fail:

| Section | What it lists |
|---------|---------------|
| 3 | Robots that sent a report with no usable program |
| 4 | Reports that cannot be read at all, such as an empty file |
| 5 | Programs the catalog leaves out because they have no name or no version |
| 6 | Robots whose report names a bundle |

`no report` in section 1 counts folders in the bucket that hold no software report. The catalog does not store those robots.
