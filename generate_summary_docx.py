#!/usr/bin/env python3
"""Generate DOCX executive summary for Kaskad Protocol audit."""

from docx import Document
from docx.shared import Inches, Pt, RGBColor
from docx.enum.text import WD_ALIGN_PARAGRAPH
from docx.enum.table import WD_TABLE_ALIGNMENT

def add_heading(doc, text, level=1):
    heading = doc.add_heading(text, level=level)
    return heading

def add_score_table(doc, items):
    """Add a table with scores."""
    table = doc.add_table(rows=1, cols=3)
    table.style = 'Table Grid'

    # Header
    hdr_cells = table.rows[0].cells
    hdr_cells[0].text = 'Element'
    hdr_cells[1].text = 'Score'
    hdr_cells[2].text = 'Status'

    for cell in hdr_cells:
        cell.paragraphs[0].runs[0].bold = True

    # Data rows
    for item in items:
        row_cells = table.add_row().cells
        row_cells[0].text = item['name']
        row_cells[1].text = f"{item['score']}/10"
        row_cells[2].text = item['status']

    return table

def main():
    doc = Document()

    # Title
    title = doc.add_heading('KASKAD PROTOCOL', 0)
    title.alignment = WD_ALIGN_PARAGRAPH.CENTER

    subtitle = doc.add_heading('Security Audit Executive Summary', level=1)
    subtitle.alignment = WD_ALIGN_PARAGRAPH.CENTER

    # Metadata
    doc.add_paragraph()
    meta = doc.add_paragraph()
    meta.add_run('Date: ').bold = True
    meta.add_run('February 2, 2026\n')
    meta.add_run('Version: ').bold = True
    meta.add_run('1.1\n')
    meta.add_run('Auditor: ').bold = True
    meta.add_run('Claude Code Security Audit\n')
    meta.add_run('Tools: ').bold = True
    meta.add_run('Foundry 1.5.1, Slither 0.11.5')

    doc.add_paragraph()

    # Overall Score
    add_heading(doc, '1. Overall Assessment', level=1)

    overall = doc.add_paragraph()
    overall.add_run('OVERALL SECURITY SCORE: 3.5/10').bold = True
    doc.add_paragraph('Status: CRITICAL - Not ready for mainnet deployment')

    # Statistics
    add_heading(doc, '2. Vulnerability Statistics', level=1)

    stats_table = doc.add_table(rows=5, cols=2)
    stats_table.style = 'Table Grid'
    stats = [
        ('Critical Vulnerabilities', '20'),
        ('High Vulnerabilities', '26'),
        ('Medium Vulnerabilities', '36'),
        ('Low Vulnerabilities', '36'),
        ('Total Findings', '118')
    ]
    for i, (label, value) in enumerate(stats):
        stats_table.rows[i].cells[0].text = label
        stats_table.rows[i].cells[1].text = value

    doc.add_paragraph()

    # Component Scores
    add_heading(doc, '3. Component Security Scores', level=1)

    components = [
        {'name': 'KSKD Token (src/KSKD.sol)', 'score': 8, 'status': 'Good'},
        {'name': 'Staking Vault (StKSKDVault.sol)', 'score': 4, 'status': 'Critical Issue'},
        {'name': 'Governance (KaskadGovernor.sol)', 'score': 2, 'status': 'Critical Issues'},
        {'name': 'Strategy (KaskadStrategy.sol)', 'score': 2, 'status': 'Critical Issues'},
        {'name': 'Rewards Controller', 'score': 3, 'status': 'Critical Issues'},
        {'name': 'Activity Tracker', 'score': 3, 'status': 'Critical Issues'},
        {'name': 'Supply Adjustment (Buyback)', 'score': 3, 'status': 'Critical Issues'},
        {'name': 'Growth Pool', 'score': 4, 'status': 'High Risk'},
        {'name': 'Emission Manager', 'score': 4, 'status': 'High Risk'},
        {'name': 'Emission Vault', 'score': 5, 'status': 'Medium Risk'},
        {'name': 'Vesting Contracts', 'score': 6, 'status': 'Medium Risk'},
        {'name': 'Revenue Splitters', 'score': 4, 'status': 'High Risk'},
        {'name': 'Basket4626', 'score': 4, 'status': 'High Risk'},
    ]
    add_score_table(doc, components)

    doc.add_paragraph()

    # Security Aspects
    add_heading(doc, '4. Security Aspect Scores', level=1)

    aspects = [
        {'name': 'Access Control', 'score': 3, 'status': 'Weak'},
        {'name': 'Flash Loan Protection', 'score': 1, 'status': 'Critical'},
        {'name': 'Oracle Security', 'score': 2, 'status': 'Critical'},
        {'name': 'Reentrancy Protection', 'score': 5, 'status': 'Partial'},
        {'name': 'Integer Safety', 'score': 6, 'status': 'Moderate'},
        {'name': 'Input Validation', 'score': 4, 'status': 'Weak'},
        {'name': 'Governance Security', 'score': 2, 'status': 'Critical'},
        {'name': 'Economic Security', 'score': 3, 'status': 'Weak'},
        {'name': 'Emergency Mechanisms', 'score': 1, 'status': 'Missing'},
        {'name': 'Centralization Risk', 'score': 4, 'status': 'High Risk'},
    ]
    add_score_table(doc, aspects)

    doc.add_paragraph()

    # Code Quality
    add_heading(doc, '5. Code Quality Scores', level=1)

    quality = [
        {'name': 'Code Structure', 'score': 7, 'status': 'Good'},
        {'name': 'Documentation', 'score': 5, 'status': 'Moderate'},
        {'name': 'Test Coverage', 'score': 6, 'status': 'Moderate'},
        {'name': 'Error Handling', 'score': 5, 'status': 'Moderate'},
        {'name': 'Gas Efficiency', 'score': 6, 'status': 'Moderate'},
    ]
    add_score_table(doc, quality)

    doc.add_paragraph()

    # Tool Results
    add_heading(doc, '6. Tool Verification Results', level=1)

    tools = [
        {'name': 'Foundry Tests (135/136)', 'score': 9, 'status': 'Passed'},
        {'name': 'Slither Analysis', 'score': 5, 'status': 'Partial (Aave compat)'},
        {'name': 'PoC Tests (4/4 confirmed)', 'score': 10, 'status': 'Vulnerabilities Confirmed'},
        {'name': 'Coverage Analysis', 'score': 0, 'status': 'Failed (stack depth)'},
    ]
    add_score_table(doc, tools)

    doc.add_paragraph()

    # Top Critical Issues
    add_heading(doc, '7. Top 5 Critical Issues', level=1)

    critical_table = doc.add_table(rows=6, cols=3)
    critical_table.style = 'Table Grid'

    headers = ['#', 'Issue', 'Impact']
    for i, h in enumerate(headers):
        critical_table.rows[0].cells[i].text = h
        critical_table.rows[0].cells[i].paragraphs[0].runs[0].bold = True

    criticals = [
        ('1', 'Flash Loan Voting Attack', 'Governance takeover'),
        ('2', 'No Voting Power Snapshot', 'Vote manipulation'),
        ('3', 'Oracle Zero Price Bug', 'Fund loss via MEV'),
        ('4', 'Epoch Desynchronization', 'Broken rewards'),
        ('5', 'Time Dilution Griefing', 'Voting power destruction'),
    ]
    for i, (num, issue, impact) in enumerate(criticals, 1):
        critical_table.rows[i].cells[0].text = num
        critical_table.rows[i].cells[1].text = issue
        critical_table.rows[i].cells[2].text = impact

    doc.add_paragraph()

    # PoC Confirmed
    add_heading(doc, '8. Confirmed Vulnerabilities (PoC)', level=1)

    poc = doc.add_paragraph()
    poc.add_run('Time Dilution Griefing Attack - CONFIRMED\n').bold = True
    poc.add_run('- Victim staking time: 365 days → 32 seconds\n')
    poc.add_run('- Time boost destroyed: 66.97% → 0%\n')
    poc.add_run('- Destruction ratio: 955,636x\n')
    poc.add_run('- Attack cost: ~0.05% (flash loan fees only)\n')
    poc.add_run('- Damage: PERMANENT\n')

    doc.add_paragraph()

    # Recommendations
    add_heading(doc, '9. Priority Recommendations', level=1)

    recs = [
        'Implement voting power snapshotting at epoch boundaries',
        'Add quorum requirements to governance',
        'Fix oracle staleness and zero price checks',
        'Synchronize epoch timestamps across contracts',
        'Add emergency pause mechanism',
        'Make stKSKD non-transferable or add recipient approval',
        'Add reentrancy guards to all claim functions',
        'Implement timelock on admin functions',
    ]
    for i, rec in enumerate(recs, 1):
        doc.add_paragraph(f'{i}. {rec}', style='List Number')

    doc.add_paragraph()

    # Conclusion
    add_heading(doc, '10. Conclusion', level=1)

    conclusion = doc.add_paragraph()
    conclusion.add_run('Deployment Readiness: ').bold = True
    conclusion.add_run('NOT READY\n\n')
    conclusion.add_run('The Kaskad Protocol contains multiple critical vulnerabilities that must be addressed before mainnet deployment. The most severe issues relate to governance manipulation via flash loans, oracle security, and the time dilution griefing attack which has been confirmed with executable proof-of-concept tests.\n\n')
    conclusion.add_run('Recommended Actions:\n').bold = True
    conclusion.add_run('1. Fix all 20 CRITICAL issues\n')
    conclusion.add_run('2. Fix all 26 HIGH issues\n')
    conclusion.add_run('3. External audit verification\n')
    conclusion.add_run('4. 30-day testnet deployment\n')
    conclusion.add_run('5. Bug bounty program launch ($100K+ for critical)')

    # Save
    doc.save('/home/user/kaskad-squashed/AUDIT_SUMMARY.docx')
    print('DOCX file created: AUDIT_SUMMARY.docx')

if __name__ == '__main__':
    main()
