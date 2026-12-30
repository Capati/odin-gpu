import type {ReactNode} from 'react';
import Link from '@docusaurus/Link';
import useDocusaurusContext from '@docusaurus/useDocusaurusContext';

export default function TutorialNextStep(): ReactNode {
  const {siteConfig} = useDocusaurusContext();
  if (!siteConfig.customFields?.tutorialEnabled) return null;

  return (
    <li>
      Work through the <Link to="/tutorial/">Tutorial</Link> to build a complete depth-tested,
      textured and lit 3D renderer step by step.
    </li>
  );
}
